# frozen_string_literal: true

# Redmine - project management software
# Copyright (C) 2006-  Jean-Philippe Lang
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

require_relative '../../test_helper'

class Redmine::ApiTest::RateLimitingTest < Redmine::ApiTest::Base
  def setup
    super
    # The test environment is configured with the :null_store cache, which
    # does not keep the request counters, so use a real store instead
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
  end

  def teardown
    super
    User.current = nil
  end

  def test_api_requests_within_the_limit_should_succeed
    with_settings :rest_api_rate_limit => '3' do
      3.times do
        get '/users/current.json', :headers => credentials('jsmith')

        assert_response :ok
      end
    end
  end

  def test_api_requests_over_the_limit_should_get_429_with_rate_limit_headers
    with_settings :rest_api_rate_limit => '2' do
      2.times do
        get '/users/current.json', :headers => credentials('jsmith')

        assert_response :ok
      end

      get '/users/current.json', :headers => credentials('jsmith')

      assert_response :too_many_requests
      assert_equal '60', response.headers['Retry-After']
      assert_equal '2', response.headers['X-RateLimit-Limit']
      assert_equal ['Rate limit exceeded. Please retry later.'], response.parsed_body['errors']
    end
  end

  def test_over_the_limit_response_should_be_available_in_xml
    with_settings :rest_api_rate_limit => '1' do
      get '/users/current.xml', :headers => credentials('jsmith')

      assert_response :ok

      get '/users/current.xml', :headers => credentials('jsmith')

      assert_response :too_many_requests
      assert_equal 'application/xml', response.media_type
      assert_select 'errors error', :text => 'Rate limit exceeded. Please retry later.'
    end
  end

  def test_rate_limit_should_be_counted_per_user
    with_settings :rest_api_rate_limit => '1' do
      get '/users/current.json', :headers => credentials('jsmith')

      assert_response :ok

      get '/users/current.json', :headers => credentials('jsmith')

      assert_response :too_many_requests

      get '/users/current.json', :headers => credentials('admin')

      assert_response :ok
    end
  end

  # Action Controller keys its counters on controller_path, so each API
  # controller gets its own bucket. Rails 8 adds a scope: option that would
  # allow a single bucket for the whole API.
  def test_rate_limit_should_be_counted_per_controller
    with_settings :rest_api_rate_limit => '1' do
      get '/users/current.json', :headers => credentials('jsmith')

      assert_response :ok

      get '/users/current.json', :headers => credentials('jsmith')

      assert_response :too_many_requests

      get '/issues.json', :headers => credentials('jsmith')

      assert_response :ok
    end
  end

  def test_anonymous_api_requests_should_be_limited_by_ip
    with_settings :rest_api_rate_limit => '1' do
      get '/issues.json'

      assert_response :ok

      get '/issues.json'

      assert_response :too_many_requests
    end
  end

  def test_rate_limit_should_not_apply_when_disabled
    with_settings :rest_api_rate_limit => '0' do
      5.times do
        get '/users/current.json', :headers => credentials('jsmith')

        assert_response :ok
      end
    end
  end

  def test_rate_limit_should_not_apply_to_web_ui_requests
    with_settings :rest_api_rate_limit => '1' do
      3.times do
        get '/login'

        assert_response :ok
      end
    end
  end
end
