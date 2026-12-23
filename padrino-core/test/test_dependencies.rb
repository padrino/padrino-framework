require_relative 'helper'
require 'tmpdir'

describe 'Dependencies' do
  describe 'when we require a dependency that have another dependency' do
    before do
      @log_level = Padrino::Logger::Config[:test]
      @io = StringIO.new
      Padrino::Logger::Config[:test] = { log_level: :error, stream: @io }
      Padrino::Logger.setup!
    end

    after do
      Padrino::Logger::Config[:test] = @log_level
      Padrino::Logger.setup!
    end

    it 'should raise an error without reloading it twice' do
      capture_io do
        assert_raises(RuntimeError) do
          Padrino.require_dependencies(
            Padrino.root('fixtures/dependencies/a.rb'),
            Padrino.root('fixtures/dependencies/b.rb'),
            Padrino.root('fixtures/dependencies/c.rb'),
            Padrino.root('fixtures/dependencies/d.rb')
          )
        end
      end
      assert_equal 1, D
      assert_match(/RuntimeError - SomeThing/, @io.string)
    end

    it 'should resolve dependency problems' do
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/a.rb'),
          Padrino.root('fixtures/dependencies/b.rb'),
          Padrino.root('fixtures/dependencies/c.rb')
        )
      end
      assert_equal %w[B C], A_result
      assert_equal 'C', B_result
      assert_equal '', @io.string
    end

    it 'should remove partially loaded constants' do
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/circular/e.rb'),
          Padrino.root('fixtures/dependencies/circular/f.rb'),
          Padrino.root('fixtures/dependencies/circular/g.rb')
        )
      end
      assert_equal ['name'], F.fields
      assert_equal '', @io.string
    end

    it 'should not silence LoadError raised in dependencies excluded from reloading' do
      capture_io do
        assert_raises(LoadError) do
          Padrino::Reloader.exclude << Padrino.root('fixtures/dependencies/linear/h.rb')
          Padrino.require_dependencies(
            Padrino.root('fixtures/dependencies/linear/h.rb'),
            Padrino.root('fixtures/dependencies/linear/i.rb')
          )
        end
      end
    end

    it 'should resolve dependency problems in a folder whose name only starts with an excluded one' do
      folder = Padrino.root('fixtures/dependencies/dbadmin')
      files = [File.join(folder, 'child.rb'), File.join(folder, 'parent.rb')]
      capture_io do
        Padrino::Reloader.exclude << folder
        assert_raises(NameError) { Padrino.require_dependencies(files) }
        Padrino::Reloader.exclude.delete(folder)
        Padrino::Reloader.exclude << Padrino.root('fixtures/dependencies/db')
        Padrino.require_dependencies(files)
      end
      assert_equal DbadminParent, DbadminChild.superclass
    ensure
      Padrino::Reloader.exclude.delete(folder)
      Padrino::Reloader.exclude.delete(Padrino.root('fixtures/dependencies/db'))
    end

    it 'should not remove constants that are newly commited in nested require_dependencies' do
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/nested/j.rb'),
          Padrino.root('fixtures/dependencies/nested/k.rb'),
          Padrino.root('fixtures/dependencies/nested/l.rb')
        )
      end
      assert_equal 'hello', M.hello
    end

    it 'should not remove constants that are already `remove_const`ed' do
      enabled = Padrino::Reloader.instance_variable_get(:@enabled)
      Padrino::Reloader.enabled = true
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/gc/t.rb'),
          Padrino.root('fixtures/dependencies/gc/u.rb')
        )
      end
      assert_equal 'hello', V.hello
    ensure
      Padrino::Reloader.enabled = enabled
    end

    describe 'change log level for :devel' do
      before do
        @log_level_devel = Padrino::Logger::Config[:test]
        @io = StringIO.new
        Padrino::Logger::Config[:test] = { log_level: :devel, stream: @io }
        Padrino::Logger.setup!
      end

      after do
        Padrino::Logger::Config[:test] = @log_level_devel
        Padrino::Logger.setup!
      end

      it 'should resolve interdependence by out/in side nested require_dependencies' do
        capture_io do
          Padrino.require_dependencies(
            Padrino.root('fixtures/dependencies/nested/ooo.rb'),
            Padrino.root('fixtures/dependencies/nested/ppp.rb'),
            Padrino.root('fixtures/dependencies/nested/qqq.rb')
          )
        end
        assert_equal 'hello', RRR.hello
        assert_equal 'hello', OOO.hello
        assert_equal 'hello', RollbackTarget.hello
        assert_match(/Removed constant RollbackTarget from Object/, @io.string)
      end
    end
  end

  describe 'when a class with methods from a gem fails partway' do
    before do
      @enabled = Padrino::Reloader.instance_variable_get(:@enabled)
      @dir = Dir.mktmpdir('partway', Padrino.root)
      @gem_dir = Dir.mktmpdir('partway-gem')
      File.write("#{@gem_dir}/macro.rb", "module PartwayMacro\n  def callback(name)\n    define_method(name) { name }\n  end\nend\n")
      require "#{@gem_dir}/macro.rb"
      # They load in this order, so a.rb and b.rb fail once. PartwayPlain has a method of its own, so it starts over.
      File.write("#{@dir}/a.rb", "class PartwayModel\n  extend PartwayMacro\n  callback :log\n  LATER = PartwayLater\nend\n")
      File.write("#{@dir}/b.rb", "class PartwayPlain\n  def log; end\n  LATER = PartwayLater\nend\n")
      File.write("#{@dir}/c.rb", "class PartwayLater; end\n")
    end

    after do
      Padrino::Reloader.enabled = @enabled
      %w[a b c].map { |name| "#{@dir}/#{name}.rb" }.each do |file|
        Padrino::Reloader::Storage.remove(file)
        Padrino::Reloader::MTIMES.delete(file)
        Padrino::Reloader.send(:untracked_files).delete(file)
        $LOADED_FEATURES.delete(file)
      end
      $LOADED_FEATURES.delete_if { |file| file.end_with?("#{File.basename(@gem_dir)}/macro.rb") }
      %i[PartwayMacro PartwayModel PartwayPlain PartwayLater].each do |name|
        Object.send(:remove_const, name) if Object.const_defined?(name, false)
      end
      FileUtils.rm_rf([@dir, @gem_dir])
    end

    { 'with the reloader' => [true, {}], 'without the reloader' => [false, {}],
      'without the reloader, in an app' => [false, { app: true }] }.each do |mode, (enabled, options)|
      it "should warn once that its body runs again on top of the first run #{mode}" do
        Padrino::Reloader.enabled = enabled
        warnings = []
        Padrino.logger.stub(:warn, ->(message) { warnings << message }) do
          capture_io { Padrino.require_dependencies("#{@dir}/*.rb", **options) }
        end

        assert_equal PartwayLater, PartwayModel::LATER
        assert_equal PartwayLater, PartwayPlain::LATER
        assert_equal 1, warnings.size, warnings.inspect
        assert_includes warnings.first, "#{@dir}/a.rb runs again"
        assert_match(/uninitialized constant .*PartwayLater/, warnings.first)
        assert_includes warnings.first, 'that PartwayModel had set'
      end
    end
  end

  describe 'when reloading is disabled' do
    before do
      @enabled = Padrino::Reloader.instance_variable_get(:@enabled)
      Padrino::Reloader.enabled = false
      @log_level = Padrino::Logger::Config[:test]
      @io = StringIO.new
      Padrino::Logger::Config[:test] = { log_level: :warn, stream: @io }
      Padrino::Logger.setup!
    end

    after do
      Padrino::Reloader.enabled = @enabled
      Padrino::Logger::Config[:test] = @log_level
      Padrino::Logger.setup!
    end

    it 'should resolve dependency problems without tracking files' do
      Padrino::Reloader::Storage.stub(:prepare, ->(*) { flunk 'should not track files' }) do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked/a.rb'),
          Padrino.root('fixtures/dependencies/untracked/b.rb')
        )
      end
      assert_equal UntrackedBase, Untracked.superclass
    end

    it 'should remove constants of a file that failed partway before retrying it' do
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/partial/a.rb'),
          Padrino.root('fixtures/dependencies/partial/b.rb')
        )
      end
      assert_includes PartialPoint.ancestors, PartialConcern
    end

    it 'should remove the nested classes of an app file that failed partway before retrying it' do
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_nested/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_nested/b.rb'),
          app: true
        )
      end
      assert_includes UntrackedNested::Form.ancestors, UntrackedNestedConcern
    end

    it 'should remove the nested classes of an app file in a namespace another file defined before retrying' do
      require Padrino.root('fixtures/dependencies/untracked_namespace/forms.rb')
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_namespace/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_namespace/b.rb'),
          app: true
        )
      end
      assert_includes UntrackedForms::Form.ancestors, UntrackedFormsConcern
    end

    it 'should keep a class that a file that failed partway refers to by an alias' do
      require Padrino.root('fixtures/dependencies/untracked_alias/target.rb')
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_alias/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_alias/b.rb'),
          app: true
        )
      end
      assert_same UntrackedAliasTarget, UntrackedAlias::Target
      assert_includes UntrackedAlias::Form.ancestors, UntrackedAliasConcern
    end

    it 'should remove the nested classes of an app file in a class another file defined before retrying' do
      require Padrino.root('fixtures/dependencies/untracked_class_namespace/user.rb')
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_class_namespace/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_class_namespace/b.rb'),
          app: true
        )
      end
      assert_includes UntrackedNamespaceUser::Form.ancestors, UntrackedNamespaceConcern
    end

    it 'should remove nested classes in a namespace that overrides the methods of Module before retrying' do
      require Padrino.root('fixtures/dependencies/untracked_override/colors.rb')
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_override/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_override/b.rb'),
          app: true
        )
      end
      assert_includes UntrackedColors::Form.ancestors, UntrackedColorsConcern
      assert_equal %i[RED GREEN], UntrackedColors.constants
    end

    it 'should remove nested classes in a namespace that overrides hash and equal? before retrying' do
      require Padrino.root('fixtures/dependencies/untracked_identity/gravatar.rb')
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_identity/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_identity/b.rb'),
          app: true
        )
      end
      assert_includes UntrackedGravatar::Form.ancestors, UntrackedGravatarConcern
    end

    it 'should retry a file whose class raises when the reloader looks at it' do
      require Padrino.root('fixtures/dependencies/untracked_reflection/payments.rb')
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_reflection/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_reflection/b.rb'),
          app: true
        )
      end
      assert_includes UntrackedPayments::Payment.ancestors, UntrackedPaymentsConcern
    end

    it 'should keep the nested classes of a dependency file, which a later file can reopen, before retrying' do
      require Padrino.root('fixtures/dependencies/untracked_reopen/base.rb')
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_reopen/gateway.rb'),
          Padrino.root('fixtures/dependencies/untracked_reopen/signing.rb')
        )
      end
      assert_equal UntrackedReopenBase, UntrackedReopen::Gateway.superclass
      assert_includes UntrackedReopen::Gateway.ancestors, UntrackedReopen::Gateway::Signing
    end

    it 'should remove the nested classes of a file that failed partway in an app before retrying it' do
      mounter = Padrino::Mounter.new('RetryingFilesDemo', app_file: Padrino.root('fixtures/dependencies/apps/retrying/app.rb'))
      Padrino.stub(:dependency_paths, []) do
        Padrino.stub(:mounted_apps, [mounter]) { capture_io { RetryingFilesDemo.setup_application! } }
      end
      assert_includes RetryingPresenters::Post.ancestors, RetryingFormatting
    end

    it 'should remove the nested classes of an app file that failed partway when its path is not normalized' do
      dir = Padrino.root('fixtures/dependencies/untracked_dotted')
      capture_io do
        Padrino.require_dependencies(File.join(dir, '..', 'untracked_dotted', 'a.rb'), File.join(dir, 'b.rb'), app: true)
      end
      assert_includes UntrackedDotted::Point.ancestors, UntrackedDottedFormat
    end

    it 'should remove the nested classes of an app file that failed partway when its path goes through a symlink' do
      Dir.mktmpdir('symlinked', Padrino.root) do |tmp|
        link = File.join(tmp, 'linked')
        File.symlink(Padrino.root('fixtures/dependencies/untracked_symlinked'), link)
        capture_io do
          Padrino.require_dependencies(File.join(link, 'a.rb'), File.join(link, 'b.rb'), app: true)
        end
      end
      assert_includes UntrackedSymlinked::Point.ancestors, UntrackedSymlinkedFormat
    end

    it 'should keep the files an app file that failed partway required loaded, without running them again' do
      Object.const_set(:UNTRACKED_REQUIRED_RUNS, [])
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_required/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_required/b.rb'),
          app: true
        )
      end
      assert_equal [:presenter], UNTRACKED_REQUIRED_RUNS
      assert_equal UntrackedRequired::Base, UntrackedRequired::Presenter.superclass
    end

    it 'should remove the nested classes of a file that failed partway in a mounted Sinatra app before retrying it' do
      Padrino::Mounter.new('SinatraRetryingDemo', app_file: Padrino.root('fixtures/dependencies/apps/sinatra_retrying/app.rb'))
      capture_io { SinatraRetryingDemo.setup_application! }
      assert_includes SinatraRetryingForms::Form.ancestors, SinatraRetryingFormat
    end

    it 'should keep a class that a file that failed partway refers to by a top-level alias' do
      require Padrino.root('fixtures/dependencies/untracked_top_alias/target.rb')
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/untracked_top_alias/a.rb'),
          Padrino.root('fixtures/dependencies/untracked_top_alias/b.rb'),
          app: true
        )
      end
      assert_same UntrackedTopTarget, UntrackedTopRef
      assert_includes UntrackedTopForm.ancestors, UntrackedTopConcern
    end

    it 'should load files required by a file that failed partway again on retry' do
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/parent/admin.rb'),
          Padrino.root('fixtures/dependencies/parent/user.rb'),
          Padrino.root('fixtures/dependencies/parent/trackable.rb')
        )
      end
      assert_equal ParentUser, ParentAdmin.superclass
      assert_includes ParentAdmin.ancestors, ParentTrackable
    end

    it 'should keep autoloads declared by a file that failed partway' do
      capture_io do
        Padrino.require_dependencies(
          Padrino.root('fixtures/dependencies/autoload/a.rb'),
          Padrino.root('fixtures/dependencies/autoload/b.rb')
        )
      end
      assert_includes AutoloadUser.ancestors, AutoloadConcern
      assert_kind_of Class, AutoloadLazy
    end

    it 'should not re-run files on reload' do
      file = Padrino.root('fixtures/dependencies/reload/untracked.rb')
      Object.const_set(:UNTRACKED_LOADS, [])
      # Only the fixture is checked for changes, not files other tests left mounted.
      Padrino.stub(:dependency_paths, [file]) do
        Padrino.stub(:mounted_apps, []) do
          Padrino::Reloader.stub(:special_files, Set.new) do
            Padrino.require_dependencies(file)
            refute Padrino::Reloader.changed?
            Padrino.reload!

            mtime = File.mtime(file)
            File.utime(mtime + 60, mtime + 60, file)
            begin
              assert Padrino::Reloader.changed?
              Padrino.reload!
              refute Padrino::Reloader.changed?
            ensure
              File.utime(mtime, mtime, file)
            end
          end
        end
      end
      assert_equal [:untracked], UNTRACKED_LOADS
      assert_match(/Skipping reload of .*untracked\.rb/, @io.string)
    end

    it 'should track and reload files loaded with force' do
      file = Padrino.root('fixtures/dependencies/reload/forced.rb')
      Object.const_set(:FORCED_LOADS, [])
      Padrino.require_dependencies(file, force: true)
      Padrino.require_dependencies(file, force: true)
      assert_equal %i[forced forced], FORCED_LOADS
    end

    it 'should keep tracking a tracked file that is required again without tracking' do
      file = Padrino.root('fixtures/dependencies/reload/shared.rb')
      Object.const_set(:SHARED_LOADS, [])
      Padrino::Reloader.safe_load(file)
      # As when an app that doesn't reload requires the files of one that does.
      Padrino.require_dependencies(file)
      Padrino.require_dependencies(file, force: true)
      assert_equal %i[shared shared], SHARED_LOADS
      refute_match(/Skipping reload/, @io.string)
    end

    it 'should not force reload files loaded without tracking' do
      file = Padrino.root('fixtures/dependencies/reload/untracked_forced.rb')
      Object.const_set(:UNTRACKED_FORCED_LOADS, [])
      Padrino.require_dependencies(file)
      Padrino.require_dependencies(file, force: true)
      assert_equal [:untracked_forced], UNTRACKED_FORCED_LOADS
      assert_match(/Skipping reload of .*untracked_forced\.rb/, @io.string)
    end

    it 'should load the files of an application that does not reload without tracking them' do
      Padrino::Mounter.new('UntrackedFilesDemo', app_file: Padrino.root('fixtures/dependencies/apps/untracked/app.rb'))
      Padrino::Reloader::Storage.stub(:prepare, ->(*) { flunk 'should not track files' }) do
        UntrackedFilesDemo.setup_application!
      end
      @app = UntrackedFilesDemo
      get '/'
      assert_equal 'untracked', body
    end

    it 'should warn and keep an application whose files were loaded without tracking on reload!' do
      Padrino::Mounter.new('KeptFilesDemo', app_file: Padrino.root('fixtures/dependencies/apps/kept/app.rb'))
      KeptFilesDemo.setup_application!
      KeptFilesDemo.before { response['X-Kept'] = 'yes' }
      @app = KeptFilesDemo
      2.times do
        refute KeptFilesDemo.reload!
        get '/'
        assert_equal 'kept', body
        assert_equal 'yes', last_response.headers['X-Kept']
      end
      assert_equal 2, @io.string.scan(/Skipping reload of KeptFilesDemo.*set :reload, true/).size
    end

    it 'should warn and keep an application on reload! when reloading is enabled after its files loaded' do
      Padrino::Mounter.new('SwitchedFilesDemo', app_file: Padrino.root('fixtures/dependencies/apps/switched/app.rb'))
      SwitchedFilesDemo.setup_application!
      SwitchedFilesDemo.before { response['X-Kept'] = 'yes' }
      Padrino::Reloader.enabled = true
      refute SwitchedFilesDemo.reload!
      @app = SwitchedFilesDemo
      get '/'
      assert_equal 'switched', body
      assert_equal 'yes', last_response.headers['X-Kept']
      assert_match(/Skipping reload of SwitchedFilesDemo/, @io.string)
    end

    it 'should reload! an application that reloads' do
      Padrino::Mounter.new('ReloadableFilesDemo', app_file: Padrino.root('fixtures/dependencies/apps/reloadable/app.rb'))
      ReloadableFilesDemo.setup_application!
      ReloadableFilesDemo.before { response['X-Kept'] = 'yes' }
      assert ReloadableFilesDemo.reload!
      @app = ReloadableFilesDemo
      get '/'
      assert_equal 'reloadable', body
      assert_nil last_response.headers['X-Kept']
      refute_match(/Skipping reload/, @io.string)
    end

    it 'should load the files of a mounted Sinatra application without tracking them' do
      Padrino::Mounter.new('UntrackedSinatraDemo', app_file: Padrino.root('fixtures/dependencies/apps/sinatra/app.rb'))
      Padrino::Reloader::Storage.stub(:prepare, ->(*) { flunk 'should not track files' }) do
        UntrackedSinatraDemo.setup_application!
      end
      @app = UntrackedSinatraDemo
      get '/'
      assert_equal 'sinatra', body
    end

    it 'should track and reload the files of an application that reloads' do
      file = Padrino.root('fixtures/dependencies/apps/reloading/controllers/main.rb')
      Object.const_set(:RELOADING_FILES_LOADS, [])
      mounter = Padrino::Mounter.new('ReloadingFilesDemo', app_file: Padrino.root('fixtures/dependencies/apps/reloading/app.rb'))
      # Only the fixture app is checked for changes.
      Padrino.stub(:dependency_paths, []) do
        Padrino.stub(:mounted_apps, [mounter]) do
          Padrino::Reloader.stub(:special_files, Set.new) do
            ReloadingFilesDemo.setup_application!
            refute Padrino::Reloader.changed?

            mtime = File.mtime(file)
            File.utime(mtime + 60, mtime + 60, file)
            begin
              Padrino.reload!
            ensure
              File.utime(mtime, mtime, file)
            end
          end
        end
      end
      assert_equal %i[loaded loaded], RELOADING_FILES_LOADS
      refute_match(/Skipping reload/, @io.string)
    end

    it 'should not run a changed file again when its application keeps itself on reload' do
      file = Padrino.root('fixtures/dependencies/apps/refusing/controllers/main.rb')
      Object.const_set(:REFUSING_FILES_LOADS, [])
      # Another path loads one of the application's files first, without tracking.
      Padrino.require_dependencies(Padrino.root('fixtures/dependencies/apps/refusing/lib/shared.rb'))
      mounter = Padrino::Mounter.new('RefusingFilesDemo', app_file: Padrino.root('fixtures/dependencies/apps/refusing/app.rb'))
      Padrino.stub(:dependency_paths, []) do
        Padrino.stub(:mounted_apps, [mounter]) do
          Padrino::Reloader.stub(:special_files, Set.new) do
            RefusingFilesDemo.setup_application!
            routes = RefusingFilesDemo.routes.size

            mtime = File.mtime(file)
            File.utime(mtime + 60, mtime + 60, file)
            begin
              2.times { Padrino.reload! }
            ensure
              File.utime(mtime, mtime, file)
            end
            assert_equal routes, RefusingFilesDemo.routes.size
          end
        end
      end
      assert_equal %i[shared loaded], REFUSING_FILES_LOADS
      assert_equal 1, @io.string.scan(/Skipping reload of RefusingFilesDemo/).size
    end

    it 'should reload every application that depends on a changed file when one keeps itself' do
      file = Padrino.root('fixtures/dependencies/apps/refusing/lib/shared.rb')
      reloaded = []
      apps = [false, true].each_with_index.map do |result, index|
        app = Object.new
        app.define_singleton_method(:dependencies) { [file] }
        app.define_singleton_method(:reload!) { (reloaded << index) && result }
        Struct.new(:app_obj).new(app)
      end
      Padrino.stub(:mounted_apps, []) do
        Padrino::Reloader.stub(:reloadable_apps, apps) { Padrino::Reloader.send(:reload_regular, file) }
      end
      assert_equal [0, 1], reloaded
    end

    it 'should track and reload the files of an application while reloading is enabled' do
      file = Padrino.root('fixtures/dependencies/apps/tracked/controllers/main.rb')
      Padrino::Reloader.enabled = true
      Padrino::Mounter.new('TrackedFilesDemo', app_file: Padrino.root('fixtures/dependencies/apps/tracked/app.rb'))
      prepare = Padrino::Reloader::Storage.method(:prepare)
      prepared = []
      record = lambda do |name|
        prepared << name
        prepare.call(name)
      end
      Padrino::Reloader::Storage.stub(:prepare, record) { TrackedFilesDemo.setup_application! }
      assert_includes prepared, file

      TrackedFilesDemo.before { response['X-Kept'] = 'yes' }
      assert TrackedFilesDemo.reload!
      @app = TrackedFilesDemo
      get '/'
      assert_equal 'tracked', body
      assert_nil last_response.headers['X-Kept']

      # Its files were tracked, so it still reloads them once reloading is off.
      Padrino::Reloader.enabled = false
      assert TrackedFilesDemo.reload!
      get '/'
      assert_equal 'tracked', body
      refute_match(/Skipping reload/, @io.string)
    end
  end

  describe 'Padrino::Reloader.enabled?' do
    before do
      @enabled = Padrino::Reloader.instance_variable_get(:@enabled)
      Padrino::Reloader.enabled = nil
    end

    after do
      Padrino::Reloader.enabled = @enabled
    end

    it 'should be enabled only in development by default' do
      refute Padrino::Reloader.enabled?
      Padrino.stub(:env, :development) { assert Padrino::Reloader.enabled? }
    end

    it 'should be configurable' do
      Padrino::Reloader.enabled = true
      assert Padrino::Reloader.enabled?
    end
  end

  describe 'Padrino::Reloader.remove_constant' do
    after do
      Object.send(:remove_const, :RemoveConstantTarget) if Object.autoload?(:RemoveConstantTarget) || Object.const_defined?(:RemoveConstantTarget, false)
    end

    it 'should not remove a newer class defined under the same name' do
      old_class = Object.const_set(:RemoveConstantTarget, Class.new)
      Object.send(:remove_const, :RemoveConstantTarget)
      new_class = Object.const_set(:RemoveConstantTarget, Class.new)
      Padrino::Reloader.remove_constant(old_class)
      assert_same new_class, Object.const_get(:RemoveConstantTarget)
      Padrino::Reloader.remove_constant(new_class)
      refute Object.const_defined?(:RemoveConstantTarget, false)
    end

    it 'should leave an autoload registered under the removed name alone' do
      old_class = Object.const_set(:RemoveConstantTarget, Class.new)
      Object.send(:remove_const, :RemoveConstantTarget)
      Object.autoload(:RemoveConstantTarget, '/nonexistent/padrino_missing_autoload.rb')
      Padrino::Reloader.remove_constant(old_class)
      assert Object.autoload?(:RemoveConstantTarget)
    end
  end
end
