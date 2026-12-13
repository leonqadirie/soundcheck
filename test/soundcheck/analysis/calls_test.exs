defmodule Soundcheck.Analysis.CallsTest do
  use Soundcheck.CheckCase

  alias Soundcheck.Analysis.Calls
  alias Soundcheck.Graph

  @sources [
    {"lib/live.ex",
     """
     defmodule Demo.Live do
       import Demo.Imported
       alias Demo.Helpers, as: H

       def own(socket), do: socket
     end
     """},
    {"lib/helpers.ex",
     """
     defmodule Demo.Helpers do
       def load(socket, opts \\\\ [], extra \\\\ nil), do: {socket, opts, extra}
     end
     """},
    {"lib/imported.ex",
     """
     defmodule Demo.Imported do
       def track(socket), do: socket
     end
     """}
  ]

  defp graph, do: @sources |> inputs() |> Graph.build(js_paths: [])

  defp callee(source, entry), do: source |> Code.string_to_quoted!() |> Calls.callee(entry)

  describe "unpipe/1" do
    test "rewrites a pipe chain into nested calls" do
      piped = quote(do: socket |> assign(:a, 1) |> Helpers.load(opts))
      assert Calls.unpipe(piped) == quote(do: Helpers.load(assign(socket, :a, 1), opts))
    end

    test "rewrites pipes nested in other expressions" do
      piped = quote(do: {:ok, socket |> assign(:a, 1)})
      assert Calls.unpipe(piped) == quote(do: {:ok, assign(socket, :a, 1)})
    end

    test "keeps the piped call's metadata" do
      {:ok, piped} = Code.string_to_quoted("socket |> assign(:a, 1)", columns: true)
      assert {:assign, meta, [_socket, :a, 1]} = Calls.unpipe(piped)
      assert meta[:column] == 11
    end

    test "leaves a pipe into a bare name" do
      piped = Code.string_to_quoted!("socket |> helper")
      assert Calls.unpipe(piped) == piped
    end
  end

  describe "callee/2" do
    setup do
      %{entry: Graph.module(graph(), Demo.Live)}
    end

    test "expands aliases and __MODULE__", %{entry: entry} do
      assert callee("H.load(socket)", entry) == {:remote, Demo.Helpers, :load, 1}
      assert callee("__MODULE__.own(socket)", entry) == {:remote, Demo.Live, :own, 1}
      assert callee(":timer.sleep(1)", entry) == {:remote, :timer, :sleep, 1}
    end

    test "names a local call", %{entry: entry} do
      assert callee("own(socket)", entry) == {:local, :own, 1}
    end

    test "reports a module computed at run time as nil", %{entry: entry} do
      assert callee("module.load(socket)", entry) == {:remote, nil, :load, 1}
    end

    test "skips field reads, operators, and special forms", %{entry: entry} do
      for source <- ["socket.assigns", "a + b", "socket = other", "case x do _ -> 1 end", "x"] do
        assert callee(source, entry) == nil, "expected no callee for: #{source}"
      end
    end
  end

  describe "resolve/3" do
    setup do
      graph = graph()
      %{graph: graph, entry: Graph.module(graph, Demo.Live)}
    end

    test "finds a remote function, counting default arguments", %{graph: graph, entry: entry} do
      for arity <- 1..3 do
        assert {:ok, %{name: Demo.Helpers}, {:load, 3}} =
                 Calls.resolve({:remote, Demo.Helpers, :load, arity}, entry, graph)
      end

      assert Calls.resolve({:remote, Demo.Helpers, :load, 4}, entry, graph) ==
               {:error, :undefined}
    end

    test "finds a local function in the module, then in its imports", %{
      graph: graph,
      entry: entry
    } do
      assert {:ok, %{name: Demo.Live}, {:own, 1}} = Calls.resolve({:local, :own, 1}, entry, graph)

      assert {:ok, %{name: Demo.Imported}, {:track, 1}} =
               Calls.resolve({:local, :track, 1}, entry, graph)

      assert Calls.resolve({:local, :assign, 3}, entry, graph) == {:error, :undefined}
    end

    test "tells a dynamic module from one outside the project", %{graph: graph, entry: entry} do
      assert Calls.resolve({:remote, nil, :load, 1}, entry, graph) == {:error, :dynamic}
      assert Calls.resolve({:remote, Enum, :map, 2}, entry, graph) == {:error, {:outside, Enum}}
    end
  end

  describe "module?/3" do
    defp module_ast(source), do: Code.string_to_quoted!(source)

    test "matches the full name and a declared alias" do
      assert Calls.module?(module_ast("Phoenix.LiveView.JS"), %{}, [Phoenix.LiveView.JS])
      assert Calls.module?(module_ast("Cmd"), %{Cmd: Phoenix.LiveView.JS}, [Phoenix.LiveView.JS])

      assert Calls.module?(module_ast("LiveView.JS"), %{LiveView: Phoenix.LiveView}, [
               Phoenix.LiveView.JS
             ])
    end

    test "matches the last segment when the source declares no alias under it" do
      assert Calls.module?(module_ast("JS"), %{}, [Phoenix.LiveView.JS])
    end

    test "near miss: the last segment is an alias of another module" do
      refute Calls.module?(module_ast("JS"), %{JS: MyApp.JS}, [Phoenix.LiveView.JS])
    end

    test "near miss: other modules and modules computed at run time" do
      refute Calls.module?(module_ast("Other.JS"), %{}, [Phoenix.LiveView.JS])
      refute Calls.module?(module_ast("module"), %{}, [Phoenix.LiveView.JS])
    end
  end

  describe "named/3" do
    test "matches local calls and remote calls through an aliased module" do
      body =
        Code.string_to_quoted!("""
        stream(socket, :a, [])
        LV.stream(socket, :b, [])
        Other.stream(socket, :c, [])
        """)

      assert [{:stream, _, [_, :a, _]}, {:stream, _, [_, :b, _]}] =
               Calls.named(body, [:stream], aliases: %{LV: Phoenix.LiveView})

      assert [_a, _b, _c] = Calls.named(body, [:stream], remote: :any)
    end
  end
end
