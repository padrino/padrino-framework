require_relative 'helper'

describe 'Module#_orig_klass_name' do
  it 'should not define Module#_orig_klass_name' do
    refute_respond_to String, :_orig_klass_name
    refute_respond_to Padrino::Utils, :_orig_klass_name
    assert_raises(NoMethodError) { Padrino::Utils._orig_klass_name }
  end
end
