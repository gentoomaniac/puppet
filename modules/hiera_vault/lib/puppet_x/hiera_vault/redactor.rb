# Local addition to the vendored hiera_vault module (not part of upstream).
#
# Every value the backend returns is registered here, and Puppet masks it in
# log messages and in the messages of report events. Puppet's own `Sensitive`
# only covers a whole resource property; this also catches secrets that show up
# in file diffs, changed-property messages and -vvv output.
#
# Not covered: values shorter than MIN_VALUE_LENGTH, other encodings of a value
# (base64, URL-encoding, ...) and files on disk.

require 'json'
require 'puppet'
require 'puppet/transaction/event'

module PuppetX
  module HieraVault
    module Redactor
      MASK = '********'
      # Shorter values ("1", "yes") would be masked all over the output.
      MIN_VALUE_LENGTH = 4
      # File diffs print a multi-line value line by line.
      MIN_LINE_LENGTH = 8

      @mutex = Mutex.new
      @secrets = []
      @pattern = nil

      class << self
        # Registers every string in a hash/array/string answer of the backend.
        def register(answer)
          new_secrets = strings_in(answer).flat_map { |value| variants_of(value) }
          @mutex.synchronize do
            merged = @secrets | new_secrets
            next if merged.size == @secrets.size

            @secrets = merged
            # Matching on bytes keeps messages in any encoding (Latin-1 diffs, binary
            # output) from raising. Regexp.union tries the alternatives in order: longest first.
            @pattern = Regexp.union(merged.map(&:b).sort_by { |secret| -secret.bytesize })
          end
        end

        def scrub(text)
          pattern = @pattern
          pattern ? text.b.gsub(pattern, MASK).force_encoding(text.encoding) : text
        end

        def scrub_if_string(value)
          value.is_a?(String) ? scrub(value) : value
        end

        private

        def strings_in(answer)
          case answer
          when String then [answer]
          when Hash then answer.values.flat_map { |value| strings_in(value) }
          when Array then answer.flat_map { |value| strings_in(value) }
          else []
          end
        end

        # The value, its long lines and the JSON-escaped form of each, as rendered
        # JSON/YAML config content may contain the escaped one.
        def variants_of(value)
          return [] if value.length < MIN_VALUE_LENGTH

          parts = [value]
          parts += value.lines.map(&:chomp).select { |line| line.strip.length >= MIN_LINE_LENGTH } if value.include?("\n")
          parts.flat_map { |part| [part, part.to_json[1..-2]] }.uniq
        end
      end

      module ScrubbedLog
        def message=(msg)
          super(msg.nil? ? msg : Redactor.scrub(msg.to_s))
        end
      end

      # Event#initialize sets its fields directly, so the constructor needs scrubbing too
      # ("Could not evaluate: ..." messages). The values are what diffs and changes print.
      module ScrubbedEvent
        SCRUBBED_FIELDS = %i[message previous_value desired_value].freeze

        SCRUBBED_FIELDS.each do |field|
          define_method("#{field}=") { |value| super(Redactor.scrub_if_string(value)) }
        end

        def initialize(...)
          super
          SCRUBBED_FIELDS.each { |field| public_send("#{field}=", public_send(field)) }
        end
      end

      Puppet::Util::Log.prepend(ScrubbedLog)
      Puppet::Transaction::Event.prepend(ScrubbedEvent)
    end
  end
end
