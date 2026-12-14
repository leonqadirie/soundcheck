defmodule Soundcheck.Analysis.HandlersTest do
  use Soundcheck.CheckCase

  alias Soundcheck.Analysis.Handlers
  alias Soundcheck.Analysis.MountHooks
  alias Soundcheck.Beam.Introspect
  alias SoundcheckFixtures.AsyncLive

  defp hooks(routes \\ []), do: MountHooks.route_hooks(routes)

  describe "handler_set/3" do
    test "reads literal, prefix, and guard-restricted event patterns" do
      {:ok, set} = Handlers.handler_set(SoundcheckFixtures.CounterLive, :handle_event, hooks())

      assert set.patterns == [
               {:literal, "inc"},
               {:prefix, "row-"},
               {:literal, "reset"},
               {:literal, "clear"}
             ]

      assert set.closed?
      assert Handlers.handles?(set, {:literal, "row-12"})
      refute Handlers.handles?(set, {:literal, "save"})
    end

    test "reads atom and tagged tuple patterns" do
      {:ok, set} = Handlers.handler_set(AsyncLive, :handle_async, hooks())
      assert set.patterns == [{:atom, :load_users}, {:tagged, :fetch, 2}]
      assert Handlers.handles?(set, {:tagged, :fetch, 2})
      refute Handlers.handles?(set, {:atom, :load_stats})
    end

    test "reads the literal a `=` in an event head binds" do
      {:ok, set} = Handlers.handler_set(SoundcheckFixtures.PatternsLive, :handle_event, hooks())

      assert [{:literal, "save"}, _binary] = set.patterns
    end

    test "an event head that is neither a literal, a prefix, nor a variable accepts everything" do
      {:ok, set} = Handlers.handler_set(SoundcheckFixtures.PatternsLive, :handle_event, hooks())

      assert [_save, :any] = set.patterns
      assert Handlers.handles?(set, {:literal, "anything"})
    end

    test "a guard that is not a chain of literal comparisons leaves the clause open" do
      {:ok, set} =
        Handlers.handler_set(SoundcheckFixtures.GuardedEventsLive, :handle_event, hooks())

      assert set.patterns == [:any]
    end

    test "several `when` guards leave the clause open" do
      {:ok, set} = Handlers.handler_set(SoundcheckFixtures.TwoGuardsLive, :handle_event, hooks())
      assert set.patterns == [:any]
    end

    test "reads tuple, tagged tuple, `=`, and map message patterns" do
      {:ok, set} = Handlers.handler_set(SoundcheckFixtures.PatternsLive, :handle_info, hooks())

      assert set.patterns == [
               {:tagged, :loaded, 3},
               {:tuple, 2},
               {:tuple, 4},
               {:atom, :tick},
               :other
             ]
    end

    test "an untagged tuple pattern accepts every tagged message of its size" do
      {:ok, set} = Handlers.handler_set(SoundcheckFixtures.PatternsLive, :handle_info, hooks())

      assert Handlers.handles?(set, {:tagged, :anything, 2})
      assert Handlers.handles?(set, {:tagged, :DOWN, 4})
      assert Handlers.handles?(set, {:tagged, :loaded, 3})
      refute Handlers.handles?(set, {:tagged, :saved, 3})
      refute Handlers.handles?(set, {:atom, :ping})
    end

    test "a catch-all clause accepts everything" do
      {:ok, set} = Handlers.handler_set(SoundcheckFixtures.CatchAllLive, :handle_info, hooks())
      assert Handlers.handles?(set, {:atom, :whatever})
    end

    test "attach_hook for the stage opens the set" do
      {:ok, set} = Handlers.handler_set(SoundcheckFixtures.AttachedLive, :handle_info, hooks())
      refute set.closed?
      assert set.open_reasons == [:attach_hook]

      {:ok, events} =
        Handlers.handler_set(SoundcheckFixtures.AttachedLive, :handle_event, hooks())

      assert events.closed?
    end

    test "attach_hook in a helper function of the module opens the set" do
      {:ok, set} =
        Handlers.handler_set(SoundcheckFixtures.LocalHelperHookLive, :handle_event, hooks())

      assert set.open_reasons == [:attach_hook]
    end

    test "attach_hook in a project function reached through a capture opens the set" do
      {:ok, info} =
        Handlers.handler_set(SoundcheckFixtures.RemoteCaptureHookLive, :handle_info, hooks())

      assert info.open_reasons == [:attach_hook]

      {:ok, events} =
        Handlers.handler_set(SoundcheckFixtures.RemoteCaptureHookLive, :handle_event, hooks())

      assert events.closed?
    end

    test "calls into project helpers and dependencies that attach nothing leave the set closed" do
      {:ok, set} =
        Handlers.handler_set(SoundcheckFixtures.NoAttachHelperLive, :handle_event, hooks())

      assert set.closed?
    end

    test "a project helper without debug info opens the set as unreadable" do
      {:ok, set} =
        Handlers.handler_set(SoundcheckFixtures.UnreadableHelperLive, :handle_event, hooks())

      refute set.closed?
      assert set.open_reasons == [:hook_module_unreadable]
    end

    test "helper modules that call each other in a cycle do not loop" do
      {:ok, plain} = Handlers.handler_set(SoundcheckFixtures.CycleLive, :handle_event, hooks())
      assert plain.closed?

      assert Handlers.attach_hook_reasons(
               SoundcheckFixtures.CycleAttachLive,
               :handle_params,
               hooks()
             ) ==
               [:attach_hook]
    end

    test "every function of a call cycle reaches the hook one of them attaches" do
      # The second LiveView enters the cycle at the other function and reads
      # the result the first walk stored.
      for live <- [
            SoundcheckFixtures.CycleTailEnterLive,
            SoundcheckFixtures.CycleTailBackLive
          ] do
        assert Handlers.attach_hook_reasons(live, :handle_info, hooks()) == [:attach_hook]
        assert Handlers.attach_hook_reasons(live, :handle_event, hooks()) == []
      end
    end

    test "a cycle that attaches a non-literal stage and reaches an unreadable helper opens every stage for both reasons" do
      # The second LiveView enters the cycle at the other function and reads
      # the result the first walk stored.
      for live <- [
            SoundcheckFixtures.CycleMixedOutLive,
            SoundcheckFixtures.CycleMixedAttachLive
          ],
          stage <- [:handle_event, :handle_info, :handle_params] do
        assert Handlers.attach_hook_reasons(live, stage, hooks()) ==
                 [:attach_hook, :hook_module_unreadable]
      end
    end

    test "attach_hook in a live_session on_mount hook opens the set" do
      {:ok, routes} = Introspect.live_routes(SoundcheckFixtures.SessionHookRouter)

      {:ok, set} =
        Handlers.handler_set(SoundcheckFixtures.SessionHookedLive, :handle_event, hooks(routes))

      assert set.open_reasons == [:attach_hook]
    end

    test "without the route, the live_session hook does not apply" do
      {:ok, set} =
        Handlers.handler_set(SoundcheckFixtures.SessionHookedLive, :handle_event, hooks())

      assert set.closed?
    end

    test "a memoized answer for one route table does not leak into another" do
      {:ok, routes} = Introspect.live_routes(SoundcheckFixtures.SessionHookRouter)

      for {given, closed?} <- [{[], true}, {routes, false}, {[], true}] do
        {:ok, set} =
          Handlers.handler_set(SoundcheckFixtures.SessionHookedLive, :handle_event, hooks(given))

        assert set.closed? == closed?
      end
    end

    test "a module without the callback has a closed, empty set" do
      assert {:ok, %{patterns: [], closed?: true}} =
               Handlers.handler_set(SoundcheckFixtures.AttachedLive, :handle_async, hooks())
    end

    test "reports unreadable modules" do
      assert {:error, :no_debug_info} =
               Handlers.handler_set(SoundcheckFixtures.NoDebugInfoLive, :handle_info, hooks())
    end
  end

  test "async_starts/1 finds start_async calls through pipes" do
    {:ok, starts} = Handlers.async_starts(AsyncLive)

    assert Enum.map(starts, & &1.message) == [
             {:atom, :load_stats},
             {:atom, :load_users},
             {:tagged, :fetch, 2}
           ]

    # start_async is a macro; its expansion keeps the line but not the column.
    assert Enum.all?(
             starts,
             &(&1.call == "start_async" and is_integer(&1.line) and is_nil(&1.column))
           )
  end

  test "self_sends/1 reads tagged tuples of any size and skips dynamic messages and other pids" do
    {:ok, sends} = Handlers.self_sends(SoundcheckFixtures.PatternsLive)

    assert Enum.map(sends, &{&1.call, &1.message}) == [{"send", {:tagged, :done, 3}}]
  end

  describe "event_heads/1" do
    test "returns each clause's literal event with the string keys its params require" do
      assert Handlers.event_heads(SoundcheckFixtures.EventPayloadsLive) ==
               {:ok,
                [
                  {"delete", ["id"]},
                  {"open", ["postId"]},
                  {"pick", ["value"]},
                  {"filter", ["q"]},
                  {"filter", []}
                ]}
    end

    test "a clause whose event is not a literal is :any" do
      assert Handlers.event_heads(SoundcheckFixtures.PatternsLive) == {:ok, [:any, :any]}
    end

    test "a module without debug info returns the error" do
      assert {:error, _reason} = Handlers.event_heads(SoundcheckFixtures.NoDebugInfoLive)
    end
  end

  test "map_pattern_pairs/1 reads both sides of a `=` and no pairs from other patterns" do
    pattern = quote(do: %{"id" => id} = %{"name" => name})

    assert [{"id", {:id, _, _}}, {"name", {:name, _, _}}] = Handlers.map_pattern_pairs(pattern)
    assert Handlers.map_pattern_pairs(quote(do: params)) == []
  end

  test "self_sends/1 finds messages sent to self" do
    {:ok, sends} = Handlers.self_sends(AsyncLive)

    assert Enum.map(sends, &{&1.call, &1.message}) == [
             {"Process.send_after", {:atom, :tick}},
             {"send", {:tagged, :loaded, 2}},
             {"send", {:atom, :ping}}
           ]
  end
end
