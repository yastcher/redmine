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

module Redmine
  # Fixed-window rate limiter for REST API requests.
  #
  # Requests are counted per caller (an opaque "bucket" string) in fixed
  # windows of WINDOW seconds. Counters live in a cache store (Rails.cache
  # by default), so no database schema change is required.
  #
  # The store is injectable, mainly for the tests: the test environment is
  # configured with the :null_store cache (config/environments/test.rb),
  # which does not keep counters.
  module ApiRateLimiter
    # Window length in seconds
    WINDOW = 60

    class << self
      attr_writer :store

      # The cache store holding the request counters
      def store
        @store ||= Rails.cache
      end

      # Increments the request counter of +bucket+ and returns true when
      # more than +limit+ requests were made within the current window,
      # false otherwise. A +limit+ of zero disables throttling.
      #
      # Fails open: with a store that does not support atomic counters
      # (e.g. the :null_store) no request is ever throttled.
      def throttled?(bucket, limit)
        return false unless limit > 0

        count = store.increment(counter_key(bucket), 1, :expires_in => WINDOW * 2)
        !count.nil? && count > limit
      end

      # Number of seconds until the current window ends, suitable for the
      # Retry-After response header
      def retry_after
        WINDOW - (Time.now.to_i % WINDOW)
      end

      private

      def counter_key(bucket)
        "api_rate_limiter/#{bucket}/#{Time.now.to_i / WINDOW}"
      end
    end
  end
end
