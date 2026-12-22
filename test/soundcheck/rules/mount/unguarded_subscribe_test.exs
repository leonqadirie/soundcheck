defmodule Soundcheck.Rules.Mount.UnguardedSubscribeTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Mount.UnguardedSubscribe

  defp live(mount_body) do
    """
    defmodule MyAppWeb.FeedLive do
      use MyAppWeb, :live_view
      alias Phoenix.PubSub

      def mount(_params, _session, socket) do
    #{mount_body}
        {:ok, socket}
      end
    end
    """
  end

  test "fires on an unguarded PubSub subscription, through aliases" do
    source = live("    PubSub.subscribe(MyApp.PubSub, \"posts\")")
    assert [diagnostic] = analyze(UnguardedSubscribe, source)
    assert text_at(source, diagnostic.primary) == "PubSub.subscribe"
    assert diagnostic.message =~ "not guarded by `connected?(socket)`"
  end

  test "fires on any *.subscribe call by default" do
    assert [_diagnostic] =
             analyze(UnguardedSubscribe, live("    MyAppWeb.Endpoint.subscribe(\"posts\")"))
  end

  test "near miss: guarded by connected?, including negations and else branches" do
    for body <- [
          "    if connected?(socket), do: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    unless !connected?(socket), do: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    if not connected?(socket), do: :ok, else: PubSub.subscribe(MyApp.PubSub, \"posts\")"
        ] do
      assert [] = analyze(UnguardedSubscribe, live(body)), "expected no finding for: #{body}"
    end
  end

  test "near miss: guarded by a compound condition that is false when disconnected" do
    for body <- [
          "    if connected?(socket) and enabled?(), do: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    if enabled?() && connected?(socket), do: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    unless not (connected?(socket) and enabled?()), do: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    if !connected?(socket) or enabled?(), do: :ok, else: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    if connected?(socket) and MyApp.Feed.subscribe(\"posts\") == :ok, do: :ok"
        ] do
      assert [] = analyze(UnguardedSubscribe, live(body)), "expected no finding for: #{body}"
    end
  end

  test "fires when the disconnected mount can still reach the subscription" do
    for body <- [
          "    if connected?(socket) or enabled?(), do: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    if connected?(socket) and enabled?(), do: :ok, else: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    if not connected?(socket) and enabled?(), do: PubSub.subscribe(MyApp.PubSub, \"posts\")",
          "    if MyApp.Feed.subscribe(\"posts\") == :ok and connected?(socket), do: :ok"
        ] do
      assert [_diagnostic] = analyze(UnguardedSubscribe, live(body)),
             "expected a finding for: #{body}"
    end
  end

  # `S` stands for the subscription.
  defp fires?(body) do
    source = body |> String.replace("S", ~s|PubSub.subscribe(MyApp.PubSub, "posts")|) |> live()
    analyze(UnguardedSubscribe, source) != []
  end

  test "near miss: guarded by operators, case, cond, with, filters, and stored results" do
    for body <- [
          "connected?(socket) && S",
          "connected?(socket) and S",
          "not connected?(socket) || S",
          "x = connected?(socket) && S",
          "case connected?(socket) do\n true -> S\n false -> :ok\n end",
          "case connected?(socket) do\n false -> :ok\n _ -> S\n end",
          "case connected?(socket) && flag?() do\n false -> :ok\n _ -> S\n end",
          "connected?(socket) |> case do\n true -> S\n false -> :ok\n end",
          "case {connected?(socket), params} do\n {true, %{}} -> S\n _ -> :ok\n end",
          "cond do\n connected?(socket) -> S\n true -> :ok\n end",
          "cond do\n !connected?(socket) -> :ok\n true -> S\n end",
          "with true <- connected?(socket), do: S",
          "with true <- connected?(socket), :ok <- S, do: :ok",
          "with false <- connected?(socket) do\n :ok\n else\n true -> S\n end",
          "for topic <- topics, connected?(socket), do: S",
          "connected? = connected?(socket)\nif connected?, do: S",
          "live = connected?(socket) and flag?()\nif not live, do: :ok, else: S",
          "live = connected?(socket)\nlater = live\nif later, do: S",
          "live = connected?(socket)\nEnum.each(topics, fn t -> if live, do: S end)",
          "live = connected?(socket)\nif flag?() do\n live = true\n end\nif live, do: S"
        ] do
      refute fires?(body), "expected no finding for:\n#{body}"
    end
  end

  test "fires when a guard lets the disconnected mount through" do
    for body <- [
          "connected?(socket) || S",
          "flag?() && S",
          "case connected?(socket) do\n true -> :ok\n false -> S\n end",
          "case connected?(socket) do\n live when flag?() -> :ok\n _ -> S\n end",
          # `flag?()` may return nil, which `false` does not match.
          "case flag?() && connected?(socket) do\n false -> :ok\n _ -> S\n end",
          "case {connected?(socket), params} do\n {true, _} -> :ok\n _ -> S\n end",
          "case {connected?(socket), flag?()} do\n {same, same} -> :ok\n _ -> S\n end",
          "cond do\n flag?() -> S\n connected?(socket) -> :ok\n true -> :ok\n end",
          "cond do\n connected?(socket) -> :ok\n true -> S\n end",
          "with true <- connected?(socket) do\n :ok\n else\n _ -> S\n end",
          "with :ok <- S, true <- connected?(socket), do: :ok",
          "for topic <- topics, flag?(topic), do: S",
          "live = connected?(socket)\nlive = live or flag?()\nif live, do: S",
          "live = connected?(socket)\n{live, _} = flag?()\nif live, do: S",
          "live = connected?(socket)\nEnum.each(topics, fn live -> if live, do: S end)",
          "live = connected?(socket)\nfor live <- topics, live, do: S",
          "live = connected?(socket)\ncase flag?() do\n live -> if live, do: S\n end",
          "live = connected?(socket)\nif live, do: :ok, else: S"
        ] do
      assert fires?(body), "expected a finding for:\n#{body}"
    end
  end

  test "honors subscribe_functions" do
    source = live("    MyApp.Feed.listen(\"posts\")")
    assert [] = analyze(UnguardedSubscribe, source)
    assert [_diagnostic] = analyze(UnguardedSubscribe, source, subscribe_functions: [~r/listen$/])
  end
end
