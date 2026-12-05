require_relative 'helper'

describe 'PadrinoConfiguration' do
  it 'should be able to store values' do
    Padrino.config.val1 = 12_345
    assert_equal 12_345, Padrino.config.val1
  end

  it 'should be able to configure with block' do
    Padrino.configure do |config|
      config.val2 = 54_321
    end
    assert_equal 54_321, Padrino.config.val2
  end

  it 'should be able to configure with block' do
    Padrino.configure :test do |config|
      config.test1 = 54_321
    end
    Padrino.configure :development do |config|
      config.test1 = 12_345
    end
    Padrino.configure :test, :development do |config|
      config.both1 = 54_321
    end
    assert_equal 54_321, Padrino.config.test1
    assert_equal 54_321, Padrino.config.both1
  end

  it 'should not use OpenStruct for Padrino.config' do
    refute_equal 'OpenStruct', Padrino.config.class.name
    refute_kind_of OpenStruct, Padrino.config if defined?(OpenStruct)
    assert_instance_of Padrino::Configuration::Config, Padrino.config
  end

  it 'should not require ostruct when loading padrino-core/configuration' do
    lib = File.expand_path('../lib', __dir__)
    # Without RUBYOPT the child ruby loads no Bundler (whose Gemfile may print), only this file.
    out = IO.popen([{ 'RUBYOPT' => nil }, RbConfig.ruby, '-I', lib, '-rpadrino-core/configuration', '-e', 'print "OpenStruct: ", defined?(OpenStruct).inspect'], &:read)
    assert_match(/^OpenStruct: nil$/, out)
  end

  it 'should support common OpenStruct reader, writer, hash, dig, equality, delete_field, freeze and marshal behaviour' do
    cfg = Padrino::Configuration::Config.new(alpha: 1, 'beta' => { nested: 'ok' })

    assert_equal 1, cfg.alpha
    assert_equal 1, cfg[:alpha]
    assert_equal 1, cfg['alpha']
    assert_nil cfg.unset_key
    assert_nil cfg[:unset_key]

    refute_respond_to cfg, :gamma
    refute_respond_to cfg, :gamma=
    cfg.gamma = 'three'
    assert_equal 'three', cfg.gamma
    assert_respond_to cfg, :gamma
    assert_respond_to cfg, :gamma=
    assert_equal 'three', cfg.method(:gamma).call

    cfg['delta'] = 4
    assert_equal 4, cfg.delta
    assert_equal 4, cfg[:delta]

    assert_raises(NoMethodError) { cfg.alpha(1) }
    assert_raises(ArgumentError) { cfg.send(:alpha=) }
    assert_raises(ArgumentError) { cfg.send(:alpha=, 1, 2) }

    as_hash = cfg.to_h
    assert_equal({ alpha: 1, beta: { nested: 'ok' }, gamma: 'three', delta: 4 }, as_hash)
    as_hash[:alpha] = 999
    assert_equal 1, cfg.alpha
    assert_equal({ 'alpha' => 1, 'beta' => { nested: 'ok' }, 'gamma' => 'three', 'delta' => 4 }, cfg.to_h { |k, v| [k.to_s, v] })

    pairs = []
    returned = cfg.each_pair { |k, v| pairs << [k, v] }
    assert_same cfg, returned
    assert_equal [[:alpha, 1], [:beta, { nested: 'ok' }], [:gamma, 'three'], [:delta, 4]], pairs
    assert_equal pairs, cfg.each_pair.to_a

    assert_equal 'ok', cfg.dig(:beta, :nested)
    assert_equal 'ok', cfg.dig('beta', :nested)
    assert_nil cfg.dig(:missing, :nested)
    assert_raises(TypeError) { cfg.dig(123, :nested) }

    same = Padrino::Configuration::Config.new(cfg.to_h)
    diff = Padrino::Configuration::Config.new(alpha: 2)
    assert_equal same, cfg
    assert cfg.eql?(same)
    assert_equal same.hash, cfg.hash
    refute_equal diff, cfg
    refute_equal cfg.to_h, cfg

    assert_equal 4, cfg.delete_field(:delta)
    assert_nil cfg.delta
    refute_respond_to cfg, :delta
    assert_raises(NameError) { cfg.delete_field(:delta) }
    assert_equal :fallback, cfg.delete_field(:delta) { :fallback }

    assert_includes cfg.inspect, 'Padrino::Configuration::Config'
    assert_includes cfg.inspect, 'alpha=1'
    recursive = Padrino::Configuration::Config.new
    recursive.self_ref = recursive
    assert_includes recursive.inspect, 'self_ref=#<Padrino::Configuration::Config ...>'

    copy = cfg.dup
    copy.alpha = 99
    assert_equal 1, cfg.alpha

    loaded = Marshal.load(Marshal.dump(cfg))
    assert_equal cfg, loaded

    cfg.freeze
    assert_equal 1, cfg.alpha
    assert_nil cfg.still_unset
    assert_raises(FrozenError) { cfg.alpha = 2 }
    assert_raises(FrozenError) { cfg.new_key = 2 }
    assert_raises(FrozenError) { cfg[:new_key] = 2 }
    assert_raises(FrozenError) { cfg.delete_field(:alpha) }
    assert cfg.clone.frozen?
    assert_raises(FrozenError) { cfg.clone[:alpha] = 2 }
    assert_raises(FrozenError) { cfg.clone.alpha = 2 }
    assert_raises(FrozenError) { cfg.clone.delete_field(:alpha) }
    refute cfg.dup.frozen?
  end

  it 'should answer respond_to? and inspect before initialize runs, as YAML loading does' do
    blank = Padrino::Configuration::Config.allocate
    refute_respond_to blank, :anything
    assert_equal '#<Padrino::Configuration::Config>', blank.inspect
  end
end
