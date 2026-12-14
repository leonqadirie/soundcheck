# `mix lint` reports filters that no longer match. Explain each exception
# here.
[
  # On Elixir 1.20 and OTP 29, Dialyzer flags MapSet opacity in recursive
  # private functions. Passing MapSet.new() through a walk that calls only
  # MapSet.member?/2 and MapSet.put/2 reproduces both warnings.
  {"lib/soundcheck/analysis/events/targets.ex", :call_without_opaque},
  {"lib/soundcheck/analysis/events/targets.ex", :call_with_opaque},
  {"lib/soundcheck/analysis/render_reach.ex", :call_without_opaque},
  {"lib/soundcheck/analysis/render_reach.ex", :call_with_opaque},
  {"lib/soundcheck/js/object_names.ex", :call_without_opaque},
  {"lib/soundcheck/js/object_names.ex", :call_with_opaque},
  {"lib/soundcheck/runner.ex", :call_without_opaque}
]
