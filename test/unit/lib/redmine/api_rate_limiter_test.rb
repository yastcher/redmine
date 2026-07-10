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

require_relative '../../../test_helper'

class Redmine::ApiRateLimiterTest < ActiveSupport::TestCase
  def setup
    Redmine::ApiRateLimiter.store = ActiveSupport::Cache::MemoryStore.new
  end

  def teardown
    Redmine::ApiRateLimiter.store = nil
  end

  def test_throttled_should_be_false_within_the_limit
    3.times do
      assert_not Redmine::ApiRateLimiter.throttled?('user/1', 3)
    end
  end

  def test_throttled_should_be_true_above_the_limit
    3.times {Redmine::ApiRateLimiter.throttled?('user/1', 3)}

    assert Redmine::ApiRateLimiter.throttled?('user/1', 3)
  end

  def test_buckets_should_be_counted_independently
    3.times {Redmine::ApiRateLimiter.throttled?('user/1', 3)}

    assert Redmine::ApiRateLimiter.throttled?('user/1', 3)
    assert_not Redmine::ApiRateLimiter.throttled?('user/2', 3)
    assert_not Redmine::ApiRateLimiter.throttled?('ip/127.0.0.1', 3)
  end

  def test_zero_limit_should_disable_throttling
    5.times do
      assert_not Redmine::ApiRateLimiter.throttled?('user/1', 0)
    end
  end

  def test_counters_should_reset_when_the_window_ends
    4.times {Redmine::ApiRateLimiter.throttled?('user/1', 3)}

    assert Redmine::ApiRateLimiter.throttled?('user/1', 3)
    travel Redmine::ApiRateLimiter::WINDOW.seconds do
      assert_not Redmine::ApiRateLimiter.throttled?('user/1', 3)
    end
  end

  def test_throttled_should_fail_open_when_the_store_does_not_count
    Redmine::ApiRateLimiter.store = ActiveSupport::Cache::NullStore.new
    5.times do
      assert_not Redmine::ApiRateLimiter.throttled?('user/1', 1)
    end
  end

  def test_retry_after_should_be_within_the_current_window
    assert_includes 1..Redmine::ApiRateLimiter::WINDOW, Redmine::ApiRateLimiter.retry_after
  end
end
