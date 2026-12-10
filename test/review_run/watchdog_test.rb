require 'minitest/autorun'

require_relative '../../lib/review_run/watchdog'

class WatchdogTest < Minitest::Test
  def dog(timeout: 60, min_free_gb: 50, paths: ['/a'], free_gb: ->(_) { 999 })
    @trips = 0
    ReviewRun::Watchdog.new(timeout: timeout, min_free_gb: min_free_gb, paths: paths, interval: 0.05,
                            on_trip: -> { @trips += 1 }, free_gb: free_gb)
  end

  def test_timeout_trips_once
    wd = dog(timeout: 0.2).start
    sleep 0.5
    wd.stop
    assert_equal 'timeout after 0.2s', wd.reason
    assert_equal 1, @trips
  end

  def test_disk_trips
    wd = dog(paths: ['/a', '/b'], free_gb: ->(p) { p == '/b' ? 12.7 : 999 }).start
    sleep 0.2
    wd.stop
    assert_equal 'disk free 12GB < 50GB on /b', wd.reason
    assert_equal 1, @trips
  end

  def test_nil_free_skipped
    wd = dog(free_gb: ->(_) { nil }).start
    sleep 0.3
    wd.stop
    assert_nil wd.reason
    assert_equal 0, @trips
  end

  def test_stop_ends_thread
    wd = dog(timeout: 0.1).start
    wd.stop
    sleep 0.3
    assert_nil wd.reason
    assert_equal 0, @trips
  end

  def test_df_free_gb
    assert_operator ReviewRun::Watchdog.df_free_gb('/'), :>, 0
    assert_nil ReviewRun::Watchdog.df_free_gb('/no/such/dir')
  end
end
