require_relative 'hiera_lookup_context'
require_relative '../../modules/hiera_vault/lib/puppet_x/hiera_vault/strict_secrets'

# Plain yaml data stands in for the Vault backend: the hook sits in Puppet's lookup, not in the backend.
RSpec.describe PuppetX::HieraVault::StrictSecrets do
  include_context 'with hiera data'

  let(:hiera_yaml) do
    <<~YAML
      vault::ok: { value: fake-value, empty: '', nothing: ~ }
      plain_key: plain-value
      config_ok: "pw=%{lookup('vault::ok.value')}"
      config_missing: "pw=%{lookup('vault::absent.value')}"
      config_wrong_field: "pw=%{lookup('vault::ok.nofield')}"
      config_empty: "pw=%{lookup('vault::ok.empty')}"
      config_plain_missing: "x=%{lookup('plain_absent')}"
    YAML
  end

  it 'finds a field of a secret, directly and in an interpolation' do
    expect(lookup('vault::ok.value')).to eq('fake-value')
    expect(lookup('config_ok')).to eq('pw=fake-value')
  end

  it 'fails on a missing secret' do
    expect { lookup('vault::absent.value') }.to raise_error(Puppet::Error, /vault::absent\.value/)
  end

  it 'fails on a missing secret in an interpolation instead of using an empty string' do
    expect { lookup('config_missing') }.to raise_error(Puppet::Error, /vault::absent\.value/)
  end

  it 'fails on a field the secret lacks, directly and in an interpolation' do
    expect { lookup('vault::ok.nofield') }.to raise_error(Puppet::Error, /vault::ok\.nofield/)
    expect { lookup('config_wrong_field') }.to raise_error(Puppet::Error, /vault::ok\.nofield/)
  end

  it 'fails on an empty or nil field, directly and in an interpolation' do
    expect { lookup('vault::ok.empty') }.to raise_error(Puppet::Error, /empty/)
    expect { lookup('vault::ok.nothing') }.to raise_error(Puppet::Error)
    expect { lookup('config_empty') }.to raise_error(Puppet::Error, /empty/)
  end

  it 'leaves other keys alone, including the empty-string default of an interpolation' do
    expect(lookup('plain_key')).to eq('plain-value')
    expect(lookup('config_plain_missing')).to eq('x=')
  end
end
