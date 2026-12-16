class RefusingFilesDemo < Padrino::Application
  set :reload, true

  def self.dependencies
    super + [Padrino.root('fixtures/dependencies/apps/refusing/lib/shared.rb')]
  end
end
