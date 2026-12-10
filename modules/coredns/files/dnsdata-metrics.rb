#!/usr/bin/env ruby
# frozen_string_literal: true

# Exports the state of the dnsdata checkout (the zone files CoreDNS serves) to node-exporter's
# textfile collector: which commit is checked out, when it arrived on this host, when the zones
# changed, and basic facts about each zone file.
#
# Paths can be overridden for tests: DNSDATA_DIR, TEXTFILE_DIR, STATE_DIR.

require 'socket'

DNSDATA_DIR = ENV.fetch('DNSDATA_DIR', '/srv/coredns/dnsdata')
TEXTFILE_DIR = ENV.fetch('TEXTFILE_DIR', '/var/lib/node_exporter/textfile')
STATE_DIR = ENV.fetch('STATE_DIR', '/var/lib/dnsdata-metrics')
OUTPUT = File.join(TEXTFILE_DIR, 'dnsdata.prom')
STATE_FILE = File.join(STATE_DIR, 'state')

HOST = Socket.gethostname.split('.').first

def git(*args)
  # safe.directory: the checkout may belong to another user than the one running this
  output = IO.popen(['git', '-c', "safe.directory=#{DNSDATA_DIR}", '-C', DNSDATA_DIR, *args], err: File::NULL, &:read)
  abort "git #{args.join(' ')} failed" unless $?.success?
  output.strip
end

# Label values come from the repo, so escape what would break the format
def escape(value)
  value.to_s.gsub('\\') { '\\\\' }.gsub('"', '\\"')
end

# HELP/TYPE header and one line per [labels, value] sample. The HELP text must be the same in
# every file that carries the metric.
def metric(name, help, samples)
  lines = ["# HELP #{name} #{help}", "# TYPE #{name} gauge"]
  samples.each do |labels, value|
    label_text = { host: HOST }.merge(labels).map { |key, label| "#{key}=\"#{escape(label)}\"" }.join(',')
    lines << "#{name}{#{label_text}} #{value}"
  end
  lines
end

# Records are the lines with data once comments are stripped, minus $TTL/$ORIGIN-style
# directives and the SOA statement (from its line to the closing parenthesis). An
# approximation: it does not follow $INCLUDE or $GENERATE, and a record wrapped over several
# lines in parentheses counts once per line.
def zone_facts(path)
  records = 0
  serial = nil
  in_soa = false
  File.foreach(path) do |line|
    line = line.sub(/;.*/, '').strip
    next if line.empty? || line.start_with?('$')

    in_soa = true if line.match?(/\sSOA\s/)
    if in_soa
      serial ||= line[/\(\s*(\d+)/, 1] || line[/\A(\d+)\b/, 1]
      in_soa = false if line.include?(')')
    else
      records += 1
    end
  end
  [records, serial]
end

commit = git('rev-parse', 'HEAD')
now = Time.now.to_i
index = File.join(DNSDATA_DIR, '.git', 'index')

# The checkout moving to another commit is the rollout. Without a state file (first run) the
# time is unknown, so use when the checkout last wrote files (the index), else now.
last_commit, rollout_time = File.exist?(STATE_FILE) ? File.read(STATE_FILE).split : []
if last_commit != commit
  rollout_time = last_commit.nil? && File.exist?(index) ? File.mtime(index).to_i : now
  Dir.mkdir(STATE_DIR) unless Dir.exist?(STATE_DIR)
  File.write(STATE_FILE, "#{commit} #{rollout_time}\n")
end

# vcsrepo runs `git fetch` on every Puppet run while the checkout is not pinned to a SHA
fetch_head = File.join(DNSDATA_DIR, '.git', 'FETCH_HEAD')
last_fetch = File.exist?(fetch_head) ? File.mtime(fetch_head).to_i : nil

zones = Dir.glob(File.join(DNSDATA_DIR, 'zones', '*.db')).sort.map do |path|
  records, serial = zone_facts(path)
  { labels: { zone: File.basename(path, '.db') }, records: records, serial: serial, bytes: File.size(path),
    changed: git('log', '-1', '--format=%ct', '--', "zones/#{File.basename(path)}") }
end

metrics = [
  metric('dnsdata_commit_info', 'Commit of the dnsdata checkout, value is always 1.',
         [[{ commit: git('rev-parse', '--short', 'HEAD'), branch: git('rev-parse', '--abbrev-ref', 'HEAD') }, 1]]),
  metric('dnsdata_commit_timestamp_seconds', 'Commit time of the checked out dnsdata commit.',
         [[{}, git('log', '-1', '--format=%ct')]]),
  metric('dnsdata_rollout_timestamp_seconds', 'When the dnsdata checkout last moved to a new commit on this host.',
         [[{}, rollout_time]]),
  metric('dnsdata_last_fetch_timestamp_seconds', 'Last successful fetch of the dnsdata repo.',
         last_fetch ? [[{}, last_fetch]] : []),
  metric('dnsdata_zone_last_change_timestamp_seconds', 'Commit time of the last commit that touched the zone file.',
         zones.map { |zone| [zone[:labels], zone[:changed]] }),
  metric('dnsdata_zone_records', 'Resource records in the zone file (approximate, see dnsdata-metrics.rb).',
         zones.map { |zone| [zone[:labels], zone[:records]] }),
  metric('dnsdata_zone_serial', 'SOA serial of the zone file.',
         zones.reject { |zone| zone[:serial].nil? }.map { |zone| [zone[:labels], zone[:serial]] }),
  metric('dnsdata_zone_file_bytes', 'Size of the zone file.',
         zones.map { |zone| [zone[:labels], zone[:bytes]] }),
  metric('dnsdata_metrics_last_run_timestamp_seconds', 'Last run of the dnsdata metrics script.',
         [[{}, now]]),
].flatten

# Write next to the target and rename, so node-exporter never reads a half-written file
tmp = "#{OUTPUT}.#{Process.pid}"
begin
  File.write(tmp, metrics.join("\n") + "\n")
  # node-exporter runs as nobody
  File.chmod(0o644, tmp)
  File.rename(tmp, OUTPUT)
ensure
  File.unlink(tmp) if File.exist?(tmp)
end
