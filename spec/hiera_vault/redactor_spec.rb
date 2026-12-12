require 'spec_helper'
require_relative '../../modules/hiera_vault/lib/puppet_x/hiera_vault/redactor'

# The redactor is global state, so every example registers its own fake values.
RSpec.describe PuppetX::HieraVault::Redactor do
  let(:mask) { described_class::MASK }

  it 'masks a registered value' do
    described_class.register('fake-password-one')
    expect(described_class.scrub('login with fake-password-one now')).to eq("login with #{mask} now")
  end

  it 'registers the strings of nested hashes and arrays' do
    described_class.register('user' => 'fake-user', 'list' => ['fake-in-array', { 'deep' => 'fake-deep-value' }], 'port' => 5432)
    expect(described_class.scrub('fake-user fake-in-array fake-deep-value 5432')).to eq("#{mask} #{mask} #{mask} 5432")
  end

  it 'masks the long lines of a multi-line value but not the short ones' do
    described_class.register("fake-first-line\nshort\nfake-third-line")
    expect(described_class.scrub('+fake-first-line')).to eq("+#{mask}")
    expect(described_class.scrub('+fake-third-line')).to eq("+#{mask}")
    expect(described_class.scrub('+short')).to eq('+short')
  end

  it 'does not register whitespace-padded short lines' do
    described_class.register("fake-start-line\n          \nfake-end-line")
    expect(described_class.scrub('          ')).to eq('          ')
  end

  it 'ignores values shorter than 4 characters' do
    described_class.register(%w[1 yes abc])
    expect(described_class.scrub('1 yes abc')).to eq('1 yes abc')
  end

  it 'masks the JSON-escaped form' do
    described_class.register(%(fake "quoted"\\value))
    expect(described_class.scrub('{"k": "fake \"quoted\"\\\\value"}')).to eq(%({"k": "#{mask}"}))
  end

  it 'masks the longest value first' do
    described_class.register(%w[fake-prefix-value fake-prefix-value-and-more])
    expect(described_class.scrub('fake-prefix-value-and-more')).to eq(mask)
  end

  it 'masks a Puppet::Util::Log message' do
    described_class.register('fake-log-secret')
    log = Puppet::Util::Log.new(level: :debug, message: 'changed content to fake-log-secret')
    expect(log.message).to eq("changed content to #{mask}")
  end

  it 'masks a Puppet::Transaction::Event message' do
    described_class.register('fake-event-secret')
    event = Puppet::Transaction::Event.new
    event.message = 'diff: fake-event-secret'
    expect(event.message).to eq("diff: #{mask}")
  end

  it 'masks a message that is not valid UTF-8' do
    described_class.register('fake-bytes-secret')
    scrubbed = described_class.scrub("caf\xE9 fake-bytes-secret".dup.force_encoding('UTF-8'))
    expect(scrubbed.b).to eq("caf\xE9 #{mask}".b)
    expect(scrubbed.encoding).to eq(Encoding::UTF_8)
  end

  it 'masks a non-ASCII secret in a binary message' do
    described_class.register('fake-sécret-ünï')
    scrubbed = described_class.scrub("\xFF\x00 fake-sécret-ünï".b)
    expect(scrubbed).to eq("\xFF\x00 #{mask}".b)
  end

  it 'masks the message and values an Event is constructed with' do
    described_class.register(%w[fake-ctor-secret fake-old-secret])
    event = Puppet::Transaction::Event.new(message: 'Could not evaluate: fake-ctor-secret', previous_value: 'fake-old-secret', desired_value: 5)
    expect(event.message).to eq("Could not evaluate: #{mask}")
    expect(event.previous_value).to eq(mask)
    expect(event.desired_value).to eq(5)
  end

  it 'leaves an unregistered message alone' do
    log = Puppet::Util::Log.new(level: :debug, message: 'nothing secret here')
    expect(log.message).to eq('nothing secret here')
  end
end
