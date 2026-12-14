defmodule Soundcheck.Graph.CurrentTest do
  use Soundcheck.CheckCase, async: false

  alias Soundcheck.Graph

  test "get/1 returns the run's graph with only the links a check needs" do
    Graph.Current.prepare(inputs("defmodule A do\nend\n"), js_paths: [])

    {%Graph{}, links} = Graph.Current.get([:live_modules, :routes])

    assert links.live_modules == []
    assert Graph.Links.routes(links) == []
    assert Graph.Links.route_hooks(links) == %Graph.RouteHooks{by_view: %{}}
    assert links.render_index == :not_linked
    assert links.js_helpers == :not_linked
  end
end
