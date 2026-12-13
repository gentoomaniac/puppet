# Stand-in for the vault gem, which the repo's Gemfile doesn't have. Only what hiera_vault.rb
# calls. The spec sets `Vault::Client.reads`: path => Secret, or an exception to raise.
module Vault
  class VaultError < StandardError; end

  class HTTPConnectionError < VaultError; end

  class HTTPError < VaultError
    attr_reader :code, :errors

    def initialize(code, errors = [])
      @code = code
      @errors = errors
      super("HTTP #{code}")
    end
  end

  Secret = Struct.new(:data)

  class Client
    class << self
      attr_accessor :reads, :paths_read
    end

    Config = Struct.new(:address, :token, :ssl_pem_file, :ssl_verify)
    Sys = Struct.new(:sealed) do
      def seal_status
        Struct.new(:sealed?).new(false)
      end
    end

    def configure
      yield Config.new
    end

    def address
      'http://vault.example.test'
    end

    def sys
      Sys.new(false)
    end

    def shutdown; end

    def logical
      self
    end

    # nil for a path that doesn't exist, as the real client returns for a 404
    def read(path)
      (self.class.paths_read ||= []) << path
      result = self.class.reads.fetch(path, nil)
      raise result if result.is_a?(Exception)

      result
    end
  end
end
