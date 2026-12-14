defmodule Soundcheck.Analysis.RenderReachTest do
  use ExUnit.Case, async: true

  import Soundcheck.HeexCase, only: [element: 2]

  alias Soundcheck.Analysis.Components.Index
  alias Soundcheck.Analysis.RenderReach
  alias Soundcheck.Heex.Parser
  alias SoundcheckFixtures.EventsComponent
  alias SoundcheckFixtures.EventsLive

  defp site(source) do
    caller = Parser.parse(source, owner: {EventsLive, :render})
    {caller, element(caller.root, ".live_component")}
  end

  defp index(sites),
    do: %Index{sites: %{{:live_component, EventsComponent} => sites}, delegators: %{}}

  test "one unguarded path makes the view unguarded and the parent appears only once" do
    template = Parser.parse("<span>Hi</span>", owner: {EventsComponent, :render})
    span = element(template.root, "span").span
    guarded = site("<.live_component :if={@show?} />")
    both = index([guarded, site("<.live_component />")])

    assert RenderReach.views(template, span, index([guarded])) == {:ok, %{EventsLive => true}}
    assert RenderReach.views(template, span, both) == {:ok, %{EventsLive => false}}
    assert RenderReach.parent_views(EventsComponent, both) == {:ok, [EventsLive]}
  end

  test "a component with no callers has no known render path" do
    assert RenderReach.parent_views(EventsComponent, index([])) ==
             {:unverifiable, :no_render_path}
  end
end
