module MemoryStoreHelper
  def with_tmp_memory_root(&block)
    Dir.mktmpdir("v1-memory-") do |dir|
      prior = Rails.configuration.x.memory_bank.v1_root
      Rails.configuration.x.memory_bank.v1_root = Pathname.new(dir)
      block.call(Pathname.new(dir))
    ensure
      Rails.configuration.x.memory_bank.v1_root = prior
    end
  end
end
