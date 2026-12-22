defmodule Soundcheck.GraphTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Graph
  alias Soundcheck.Graph.RenderIndex
  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Template
  alias Soundcheck.Route

  @tag :tmp_dir
  test "build indexes shared template owners and combines unreadable HEEx and JS paths", %{
    tmp_dir: dir
  } do
    template = Path.join(dir, "card.html.heex")
    broken_heex = Path.join(dir, "broken.html.heex")
    broken_js = Path.join(dir, "broken.js")
    File.write!(template, "<div>Card</div>")
    File.write!(Path.join(dir, "app.js"), "export const Hooks = {}")
    File.ln_s!(Path.join(dir, "missing"), broken_heex)
    File.ln_s!(Path.join(dir, "missing"), broken_js)

    inputs =
      for name <- ["First", "Second"] do
        source = """
        defmodule Demo.#{name} do
          use Phoenix.Component
          embed_templates "*"
        end
        """

        {:ok, input} = Graph.Input.parse(Path.join(dir, "#{name}.ex"), source)
        input
      end

    graph = Graph.build(inputs, js_paths: [dir])

    assert Graph.summary(graph) == %{modules: 2, templates: 2, js_files: 1}
    assert graph.unreadable == [broken_heex, broken_js]
    assert [%{file: ^template, root: root} = first] = Graph.templates_of(graph, Demo.First, :card)

    assert [%{file: ^template, root: ^root} = second] =
             Graph.templates_of(graph, Demo.Second, :card)

    assert Graph.templates_of(graph, Demo.First) == [first]
    assert Graph.templates_of(graph, Demo.Second) == [second]
  end

  test "a link's accessor raises until Graph.Linker adds it" do
    graph = Graph.build([], js_paths: [])
    links = %Graph.Links{}

    assert_raise ArgumentError, ~r/no :routes link/, fn -> Graph.Links.routes(links) end
    assert_raise ArgumentError, ~r/no :routes link/, fn -> Graph.Links.route_hooks(links) end
    assert Graph.Links.routes(Graph.Linker.link(graph, [:routes])) == []
  end

  test "the routes link also indexes live session hooks" do
    {inputs, [], []} = Graph.Input.load(["test/support/fixtures/session_hooks.ex"])
    links = inputs |> Graph.build(js_paths: []) |> Graph.Linker.link([:routes])

    assert [%Route{live_view: view}] = Graph.Links.routes(links)

    assert Graph.Links.route_hooks(links) == %Graph.RouteHooks{
             by_view: %{view => [{SoundcheckFixtures.SessionEventHook, :default}]}
           }
  end

  test "the render index resolves stored positions to the caller and element" do
    {inputs, [], []} = Graph.Input.load(["test/support/fixtures/events.ex"])
    graph = Graph.build(inputs, js_paths: [])
    callee = {:function, SoundcheckFixtures.EventComponents, :save_button}
    stored = Graph.Linker.compute(:render_index, graph)

    assert %RenderIndex{sites: %{^callee => [{SoundcheckFixtures.EventsLive, :render, 0, 0}]}} =
             stored

    assert %RenderIndex{
             sites: %{^callee => [{%Template{owner: owner}, %Node.Element{tag: ".save_button"}}]}
           } =
             Graph.Linker.resolve(:render_index, stored, graph)

    assert owner == {SoundcheckFixtures.EventsLive, :render}
  end

  test "build/2 rejects unknown options" do
    assert_raise ArgumentError, ~r/unknown keys \[:js_path\]/, fn ->
      Graph.build([], js_path: ["assets/js"])
    end
  end
end
