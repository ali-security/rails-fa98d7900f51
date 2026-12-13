# frozen_string_literal: true

require "abstract_unit"
require_relative "store_shared_tests"

class CacheStoreTest < ActionDispatch::IntegrationTest
  include StoreSharedTests

  class TestController < ActionController::Base
    def no_session_access
      head :ok
    end

    def set_session_value
      session[:foo] = "bar"
      head :ok
    end

    def set_serialized_session_value
      session[:foo] = SessionAutoloadTest::Foo.new
      head :ok
    end

    def get_session_value
      render plain: "foo: #{session[:foo].inspect}"
    end

    def get_session_id
      render plain: "#{request.session.id.public_id}"
    end

    def call_reset_session
      session[:bar]
      reset_session
      session[:bar] = "baz"
      head :ok
    end
  end

  def test_setting_and_getting_session_value
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]

      get "/get_session_value"
      assert_response :success
      assert_equal 'foo: "bar"', response.body
    end
  end

  def test_getting_nil_session_value
    with_test_route_set do
      get "/get_session_value"
      assert_response :success
      assert_equal "foo: nil", response.body
    end
  end

  def test_getting_session_value_after_session_reset
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]
      session_cookie = cookies.get_cookie(SessionKey)

      get "/call_reset_session"
      assert_response :success
      assert_not_equal [], headers["Set-Cookie"]

      cookies << session_cookie # replace our new session_id with our old, pre-reset session_id

      get "/get_session_value"
      assert_response :success
      assert_equal "foo: nil", response.body, "data for this session should have been obliterated from cache"
    end
  end

  def test_getting_from_nonexistent_session
    with_test_route_set do
      get "/get_session_value"
      assert_response :success
      assert_equal "foo: nil", response.body
      assert_nil cookies[SessionKey], "should only create session on write, not read"
    end
  end

  def test_setting_session_value_after_session_reset
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]
      session_id = cookies[SessionKey]

      get "/call_reset_session"
      assert_response :success
      assert_not_equal [], headers["Set-Cookie"]
      assert_not_nil headers["Set-Cookie"]

      get "/get_session_value"
      assert_response :success
      assert_equal "foo: nil", response.body

      get "/get_session_id"
      assert_response :success
      assert_not_equal session_id, response.body
    end
  end

  def test_getting_session_id
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]
      session_id = cookies[SessionKey]

      get "/get_session_id"
      assert_response :success
      assert_equal session_id, response.body, "should be able to read session id without accessing the session hash"
    end
  end

  def test_deserializes_unloaded_class
    with_test_route_set do
      with_autoload_path "session_autoload_test" do
        get "/set_serialized_session_value"
        assert_response :success
        assert cookies[SessionKey]
      end
      with_autoload_path "session_autoload_test" do
        get "/get_session_id"
        assert_response :success
      end
      with_autoload_path "session_autoload_test" do
        get "/get_session_value"
        assert_response :success
        assert_equal 'foo: #<SessionAutoloadTest::Foo bar:"baz">', response.body, "should auto-load unloaded class"
      end
    end
  end

  def test_doesnt_write_session_cookie_if_session_id_is_already_exists
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]

      get "/get_session_value"
      assert_response :success
      assert_nil headers["Set-Cookie"], "should not resend the cookie again if session_id cookie is already exists"
    end
  end

  def test_prevents_session_fixation
    with_test_route_set do
      sid = Rack::Session::SessionId.new("0xhax")
      assert_nil @cache.read(cache_key(sid.private_id))

      cookies[SessionKey] = sid.public_id
      get "/set_session_value"

      assert_response :success
      assert_not_nil cookies[SessionKey]
      assert_not_equal sid.public_id, cookies[SessionKey]
      assert_nil @cache.read(cache_key(sid.private_id))
      assert_equal(
        { "foo" => "bar" },
        @cache.read(cache_key(Rack::Session::SessionId.new(cookies[SessionKey]).private_id))
      )
    end
  end

  def test_can_read_session_with_legacy_id
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]

      sid = Rack::Session::SessionId.new(cookies[SessionKey])
      session = @cache.read(cache_key(sid.private_id))
      @cache.delete(cache_key(sid.private_id))
      @cache.write(cache_key(sid.public_id), session)

      get "/get_session_value"
      assert_response :success
      assert_equal 'foo: "bar"', response.body
    end
  end

  def test_drop_session_in_the_legacy_id_as_well
    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      assert cookies[SessionKey]

      sid = Rack::Session::SessionId.new(cookies[SessionKey])
      session = @cache.read(cache_key(sid.private_id))
      @cache.delete(cache_key(sid.private_id))
      @cache.write(cache_key(sid.public_id), session)

      get "/call_reset_session"
      assert_response :success
      assert_not_equal [], headers["Set-Cookie"]

      assert_nil @cache.read(cache_key(sid.private_id))
      assert_nil @cache.read(cache_key(sid.public_id))
    end
  end

  def test_cookie_only_false_reads_session_id_from_params
    cookie_options(cookie_only: false)

    with_test_route_set do
      get "/set_session_value"
      assert_response :success
      session_id = cookies[SessionKey]

      reset!

      get "/get_session_value", params: { SessionKey => session_id }
      assert_response :success
      assert_equal 'foo: "bar"', response.body
    end
  end

  def test_same_site_in_subclass_default_options_wins_over_default
    @session_store_class = Class.new(ActionDispatch::Session::CacheStore) do
      const_set(:DEFAULT_OPTIONS, superclass::DEFAULT_OPTIONS.merge(same_site: :strict).freeze)
    end

    with_test_route_set do
      get "/set_session_value"
      assert_set_cookie_attributes(SessionKey, "SameSite=Strict")
    end
  end

  def test_initialize_does_not_add_same_site_to_the_callers_options
    options = { cache: ActiveSupport::Cache::MemoryStore.new }
    ActionDispatch::Session::CacheStore.new(->(env) { [200, {}, []] }, options)

    assert_not options.key?(:same_site)
  end

  private
    def cache_key(id)
      "_session_id:#{id}"
    end

    def with_test_route_set
      with_routing do |set|
        set.draw do
          ActionDispatch.deprecator.silence do
            get ":action", to: ::CacheStoreTest::TestController
          end
        end

        @app = self.class.build_app(set) do |middleware|
          @cache = ActiveSupport::Cache::MemoryStore.new
          store_class = @session_store_class || ActionDispatch::Session::CacheStore
          middleware.use store_class, cookie_options.reverse_merge({ key: SessionKey, cache: @cache })
          middleware.delete ActionDispatch::ShowExceptions
        end

        yield
      end
    end
end
