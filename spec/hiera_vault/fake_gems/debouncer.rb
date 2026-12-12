# Stand-in for the debouncer gem: hiera_vault.rb only needs `call` to do nothing.
class Debouncer
  def initialize(_seconds, &_block); end

  def call; end
end
