require File.expand_path("#{__dir__}/helper")

describe 'mock_app' do
  it 'should send requests to the app built last' do
    assert_equal(%w[one two], %w[one two].map do |name|
      mock_app { get('/') { name } }
      get('/').body
    end)
  end
end
