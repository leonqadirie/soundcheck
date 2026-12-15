defmodule Soundcheck.Rules.Streams.ListAssignCandidatesTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Streams.StreamCandidate
  alias Soundcheck.Rules.Streams.TemporaryAssignCandidate

  defp live(callbacks, template) do
    """
    defmodule MyAppWeb.FeedLive do
      use MyAppWeb, :live_view

    #{callbacks}

      def render(assigns) do
        ~H\"\"\"
    #{template}
        \"\"\"
      end
    end
    """
  end

  describe "StreamCandidate (SC1104)" do
    @loop ~S|<p :for={message <- @messages}>{message}</p>|

    test "fires on update with append or prepend functions" do
      for writer <- [
            "update(socket, :messages, &(&1 ++ [message]))",
            "update(socket, :messages, &[message | &1])",
            "update(socket, :messages, fn messages -> messages ++ [message] end)",
            "socket |> update(:messages, &(&1 ++ [message]))",
            "assign(socket, :messages, socket.assigns.messages ++ [message])"
          ] do
        source =
          live("  def handle_info({:new, message}, socket), do: {:noreply, #{writer}}", @loop)

        assert [diagnostic] = analyze(StreamCandidate, source),
               "expected a finding for: #{writer}"

        assert diagnostic.message =~ "`:messages` grows one item at a time"
      end
    end

    test "near miss: full replacement, or no :for over the key" do
      replace =
        live(
          "  def handle_info(:reload, socket), do: {:noreply, assign(socket, :messages, list())}",
          @loop
        )

      assert [] = analyze(StreamCandidate, replace)

      unlooped =
        live(
          "  def handle_info({:new, m}, socket), do: {:noreply, update(socket, :messages, &(&1 ++ [m]))}",
          "{length(@messages)}"
        )

      assert [] = analyze(StreamCandidate, unlooped)
    end
  end

  describe "TemporaryAssignCandidate (SC1105)" do
    @lines ~S|<p :for={line <- @log_lines}>{line}</p>|
    @refresh "  def handle_event(\"refresh\", _, socket), do: {:noreply, assign(socket, :log_lines, fetch())}"

    test "fires on a key replaced whole and rendered once in :for" do
      source = live(@refresh, @lines)
      assert [diagnostic] = analyze(TemporaryAssignCandidate, source)
      assert text_at(source, diagnostic.primary) == "assign"
    end

    test "near miss: read in code, read twice, updated, or already temporary" do
      for {callbacks, template} <- [
            {@refresh <> "\n  def handle_event(\"count\", _, s), do: length(s.assigns.log_lines)",
             @lines},
            {@refresh, @lines <> "{length(@log_lines)}"},
            {@refresh <> "\n  def handle_info(l, s), do: update(s, :log_lines, &[l | &1])",
             @lines},
            {"  def mount(_, _, s), do: {:ok, assign(s, :log_lines, []), temporary_assigns: [log_lines: []]}",
             @lines}
          ] do
        source = live(callbacks, template)

        assert [] = analyze(TemporaryAssignCandidate, source),
               "expected no finding for: #{callbacks}"
      end
    end
  end
end
