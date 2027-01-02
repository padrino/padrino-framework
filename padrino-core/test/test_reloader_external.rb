require_relative 'helper'

require_relative 'fixtures/reloadable_apps/main/app'

describe 'ExternalReloader' do
  describe 'for external app' do
    before do
      Padrino.clear!
      Padrino.mount('ReloadableApp::External').to('/reloadable/external')
      Padrino.mount('ReloadableApp::Main').to('/reloadable')
      Padrino.load!
    end

    after { Padrino.clear! }

    it 'should avoid reloading the file if its path is not started with Padrino.root' do
      @app = Padrino.application
      Padrino.stub(:root, File.expand_path("#{__dir__}/fixtures/reloadable_apps/main")) do
        get '/reloadable/external/base'
      end
      assert_equal 'Hello External App', body
    end

    it 'should keep serving an app in a folder next to Padrino.root that shares its name as a prefix' do
      @app = Padrino.application
      Padrino.stub(:root, File.expand_path("#{__dir__}/fixtures/reloadable_apps/ext")) do
        Padrino.reload!
        get '/reloadable/external/base'
      end
      assert_equal 'Hello External App', body
    end
  end
end
