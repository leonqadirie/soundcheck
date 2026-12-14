defmodule Soundcheck.GraphTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Graph

  @tag :tmp_dir
  test "skips JavaScript files it cannot read", %{tmp_dir: tmp_dir} do
    File.write!(Path.join(tmp_dir, "app.js"), "export const Hooks = {}\n")
    File.ln_s!(Path.join(tmp_dir, "missing.js"), Path.join(tmp_dir, "broken.js"))

    assert [%{file: file}] = Graph.build([], js_paths: [tmp_dir]).js
    assert Path.basename(file) == "app.js"
  end

  @tag :tmp_dir
  test "extracts a JavaScript file once when js_paths overlap", %{tmp_dir: tmp_dir} do
    hooks = Path.join(tmp_dir, "hooks")
    File.mkdir_p!(hooks)
    File.write!(Path.join(tmp_dir, "app.js"), "export const Hooks = {}\n")
    File.write!(Path.join(hooks, "chart.js"), "export default {}\n")

    graph = Graph.build([], js_paths: [tmp_dir, hooks, Path.join(tmp_dir, "./hooks")])

    assert graph.js |> Enum.map(&Path.basename(&1.file)) |> Enum.sort() == ["app.js", "chart.js"]
    assert Graph.summary(graph).js_files == 2
  end

  @tag :tmp_dir
  test "scans a js_path under vendor but skips vendor dirs inside a js_path", %{tmp_dir: tmp_dir} do
    files = %{
      "assets/js/app.js" => "export const Hooks = {}\n",
      "assets/js/vendor/topbar.js" => "export default {}\n",
      "assets/js/node_modules/lib/index.js" => "export default {}\n",
      "assets/vendor/hooks/chart.js" => "export default {}\n",
      "assets/vendor/hooks/vendor/dep.js" => "export default {}\n",
      "assets/vendor/hooks/charts/vendor/dep.js" => "export default {}\n",
      "assets/vendor/other.js" => "export default {}\n"
    }

    for {relative, source} <- files do
      path = Path.join(tmp_dir, relative)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, source)
    end

    js_paths = Enum.map(["assets/js", "assets/vendor/hooks"], &Path.join(tmp_dir, &1))
    graph = Graph.build([], js_paths: js_paths)

    assert graph.js |> Enum.map(&Path.relative_to(&1.file, tmp_dir)) |> Enum.sort() ==
             ["assets/js/app.js", "assets/vendor/hooks/chart.js"]
  end

  @tag :tmp_dir
  test "names an embedded template's owner after its file", %{tmp_dir: tmp_dir} do
    file = Path.join(tmp_dir, "pages.ex")

    source = """
    defmodule Demo.Pages do
      use Phoenix.Component
      embed_templates "pages/*"
    end
    """

    File.mkdir_p!(Path.join(tmp_dir, "pages"))
    File.write!(Path.join(tmp_dir, "pages/landing_page.html.heex"), "<h1>Welcome</h1>\n")

    {:ok, input} = Graph.Input.parse(file, source)
    graph = Graph.build([input], js_paths: [])

    assert [%{origin: :file, owner: {Demo.Pages, :landing_page}}] = graph.templates
    assert [_template] = Graph.templates_of(graph, Demo.Pages, :landing_page)
  end

  @tag :tmp_dir
  test "applies embed_templates' :root and :suffix options", %{tmp_dir: tmp_dir} do
    file = Path.join(tmp_dir, "web/pages.ex")

    source = """
    defmodule Demo.Pages do
      use Phoenix.Component
      embed_templates "*", root: "../templates", suffix: "_page"
    end
    """

    File.mkdir_p!(Path.join(tmp_dir, "templates"))
    template = Path.join(tmp_dir, "templates/about.html.heex")
    File.write!(template, "<h1>About</h1>\n")

    {:ok, input} = Graph.Input.parse(file, source)
    graph = Graph.build([input], js_paths: [])

    assert [%{file: ^template, owner: {Demo.Pages, :about_page}}] = graph.templates
  end

  describe "a template file that two modules embed" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir} do
      File.mkdir_p!(Path.join(tmp_dir, "shared"))
      template = Path.join(tmp_dir, "shared/card.html.heex")
      File.write!(template, ~s(<div phx-click="open">Card</div>\n))

      inputs =
        for name <- ["First", "Second"] do
          source = """
          defmodule Demo.#{name} do
            use Phoenix.Component
            embed_templates "shared/*"
          end
          """

          {:ok, input} =
            Graph.Input.parse(Path.join(tmp_dir, "#{String.downcase(name)}.ex"), source)

          input
        end

      %{inputs: inputs, template: template}
    end

    test "keeps one template per owner", %{inputs: inputs, template: template} do
      graph = Graph.build(inputs, js_paths: [])

      assert [%{file: ^template, root: root}] = Graph.templates_of(graph, Demo.First, :card)
      assert [%{file: ^template, root: ^root}] = Graph.templates_of(graph, Demo.Second, :card)
      assert [_template] = Graph.templates_of(graph, Demo.First)
      assert [_template] = Graph.templates_of(graph, Demo.Second)
    end

    test "keeps both owners whichever module comes first", %{inputs: inputs} do
      owners = fn inputs ->
        graph = Graph.build(inputs, js_paths: [])
        graph.templates |> Enum.map(& &1.owner) |> Enum.sort()
      end

      assert owners.(inputs) == [{Demo.First, :card}, {Demo.Second, :card}]
      assert owners.(Enum.reverse(inputs)) == owners.(inputs)
    end

    test "a module that lists the file twice owns it once", %{tmp_dir: tmp_dir} do
      source = """
      defmodule Demo.Twice do
        use Phoenix.Component
        embed_templates "shared/*"
        embed_templates "shared/card*"
      end
      """

      {:ok, input} = Graph.Input.parse(Path.join(tmp_dir, "twice.ex"), source)
      graph = Graph.build([input], js_paths: [])

      assert [%{owner: {Demo.Twice, :card}}] = graph.templates
    end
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
