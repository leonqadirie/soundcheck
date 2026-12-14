defmodule Soundcheck.GraphTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Graph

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

  test "a link's accessor raises until Graph.Link adds it" do
    graph = Graph.build([], js_paths: [])

    assert_raise ArgumentError, ~r/no :routes link/, fn -> Graph.routes(graph) end
    assert_raise ArgumentError, ~r/no :routes link/, fn -> Graph.route_hooks(graph) end
    assert Graph.routes(Graph.Link.link(graph, [:routes])) == []
  end

  test "the routes link also indexes live session hooks" do
    {inputs, []} = Graph.Input.load(["test/support/fixtures/session_hooks.ex"])
    graph = inputs |> Graph.build(js_paths: []) |> Graph.Link.link([:routes])

    assert [%{live_view: view}] = Graph.routes(graph)

    assert Graph.route_hooks(graph).by_view == %{
             view => [{SoundcheckFixtures.SessionEventHook, :default}]
           }
  end

  test "a link's accessor raises on the stored form of the link" do
    graph = Graph.build([], js_paths: [])
    stored = Graph.Link.compute(:routes, graph)

    assert_raise ArgumentError, ~r/stored form of the :routes link/, fn ->
      Graph.routes(%{graph | routes: stored})
    end
  end

  test "Graph.Link keeps the links a graph already holds" do
    graph = %{Graph.build([], js_paths: []) | routes: %{routes: [:kept], hooks: %{}}}

    assert Graph.Link.link(graph, [:routes]) == graph
  end

  test "build/2 rejects unknown options" do
    assert_raise ArgumentError, ~r/unknown keys \[:js_path\]/, fn ->
      Graph.build([], js_path: ["assets/js"])
    end
  end
end
