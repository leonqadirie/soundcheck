Credo.Application.start(nil, nil)
# Silence the missing-plugin hint when tests remove the cache table. Cache
# tests reset the flag to observe it.
Soundcheck.CacheHint.silence()
ExUnit.start()
