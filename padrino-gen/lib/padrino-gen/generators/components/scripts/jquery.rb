def setup_script
  # jQuery 3.7.1 and the Padrino jQuery UJS adapter, vendored so generating needs no network.
  copy_file('templates/jquery/jquery.js',     destination_root('/public/javascripts/jquery.js'),     skip: true)
  copy_file('templates/jquery/jquery-ujs.js', destination_root('/public/javascripts/jquery-ujs.js'), skip: true)
  create_file(destination_root('/public/javascripts/application.js'), '// Put your application scripts here', skip: true)
end
