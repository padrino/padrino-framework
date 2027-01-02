require_relative '../helper'
require 'open3'

# Generates a project with two admins and runs the specs of ../new_admin in it, in a process of their own.
describe 'A new admin' do
  { 'activerecord' => 'haml', 'sequel' => 'slim' }.each do |orm, renderer|
    it "works on #{orm}" do
      skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'
      account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      root = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex}"
      project = "#{root}/sample_project"
      capture_io do
        generate(:project, 'sample_project', "--root=#{root}", "-d=#{orm}", "-e=#{renderer}")
        # Templates that the project changed for an older design are not for this one.
        templates = File.expand_path('../../lib/padrino-admin/generators/templates/legacy', __dir__)
        FileUtils.mkdir_p("#{project}/generators/templates/erb")
        FileUtils.cp_r(["#{templates}/app", "#{templates}/page"], "#{project}/generators/templates")
        FileUtils.cp_r("#{templates}/erb/page", "#{project}/generators/templates/erb")
        generate(:admin_app, "--root=#{project}")
        generate(:admin_app, '-a=staff', "--root=#{project}")
      end

      specs = Dir[File.expand_path(ENV['SPECS'] || '*_spec.rb', "#{__dir__}/../new_admin")].sort
      env = { 'ORM' => orm, 'THOR_COLUMNS' => '80', 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__) }
      code = specs.map { |spec| "require #{spec.inspect}" }.join(';')
      output, status = Open3.capture2e(env, RbConfig.ruby, '-EUTF-8', '-rbundler/setup', '-e', code, '--', *ENV['SPECS_ARGS'].to_s.split, chdir: project)
      output = output.dup.force_encoding('UTF-8').scrub
      assert status.success?, output
      assert_match(/[1-9]\d* runs/, output)
      puts output if ENV['SPECS_ARGS']
    ensure
      FileUtils.rm_rf(root) if root
      Object.const_set(:Account, account) if account && !Object.const_defined?(:Account, false)
    end
  end
end
