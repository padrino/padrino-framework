PADRINO_ROOT = __dir__ unless defined? PADRINO_ROOT

class ServingDemo < Padrino::Application
  set :reload, true
  ServingHold.on_load&.call

  get('/') { 'served' }
  get('/hold') { ServingHold.on_hold.call }
end

class ServingOtherDemo < Padrino::Application
  set :reload, true
  get('/') { 'other' }
  get('/hold') { ServingHold.on_hold.call }
end

class ServingThirdDemo < Padrino::Application
  set :reload, true
  get('/hold') { ServingHold.on_hold.call }
end
