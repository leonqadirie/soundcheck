defmodule Soundcheck.Rules.Callbacks.BlockingCallInHandlerTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Callbacks.BlockingCallInHandler

  defp handler(body) do
    """
    defmodule MyAppWeb.PricesLive do
      use MyAppWeb, :live_view

      def handle_event("refresh", _params, socket) do
    #{body}
      end
    end
    """
  end

  describe "SC0602 BlockingCallInHandler" do
    test "fires on sleeps, awaits, and HTTP calls" do
      source =
        handler("""
            Process.sleep(100)
            :timer.sleep(100)
            Task.await(Task.async(fn -> :ok end))
            Req.get!("/prices")
            {:noreply, socket}
        """)

      assert diagnostics = analyze(BlockingCallInHandler, source)

      assert Enum.map(diagnostics, &text_at(source, &1.primary)) ==
               ["Process.sleep", ":timer.sleep", "Task.await", "Req.get!"]

      assert hd(diagnostics).message =~ "blocks `handle_event/3`"
    end

    test "fires on blocking calls in closures that run inline" do
      source =
        handler("""
            Enum.each([1, 2], fn id -> Req.get!("/prices/\#{id}") end)
            {:noreply, then(socket, fn s -> Process.sleep(10) && s end)}
        """)

      assert diagnostics = analyze(BlockingCallInHandler, source)
      assert Enum.map(diagnostics, &text_at(source, &1.primary)) == ["Req.get!", "Process.sleep"]
    end

    test "fires on receive without after" do
      source = handler("    receive do\n      :done -> {:noreply, socket}\n    end")
      assert [diagnostic] = analyze(BlockingCallInHandler, source)
      assert text_at(source, diagnostic.primary) == "receive"
    end

    test "near miss: closures, bounded receive, and other callbacks" do
      for body <- [
            "    {:noreply, start_async(socket, :prices, fn -> Req.get!(\"/prices\") end)}",
            "    receive do\n      :done -> :ok\n    after\n      0 -> :ok\n    end\n    {:noreply, socket}"
          ] do
        assert [] = analyze(BlockingCallInHandler, handler(body)),
               "expected no finding for: #{body}"
      end

      source = """
      defmodule MyAppWeb.PricesLive do
        use MyAppWeb, :live_view
        def render_prices, do: Process.sleep(1)
      end
      """

      assert [] = analyze(BlockingCallInHandler, source)
    end

    test "honors blocking_functions" do
      source = handler("    MyApp.Sync.wait()\n    {:noreply, socket}")
      assert [] = analyze(BlockingCallInHandler, source)

      assert [_diagnostic] =
               analyze(BlockingCallInHandler, source, blocking_functions: [{MyApp.Sync, :wait}])
    end
  end
end
