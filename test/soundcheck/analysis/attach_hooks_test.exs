defmodule Soundcheck.Analysis.AttachHooksTest do
  use Soundcheck.CheckCase

  alias Soundcheck.Analysis.AttachHooks
  alias Soundcheck.Analysis.MountHooks

  defp hooks(routes \\ []), do: MountHooks.route_hooks(routes)

  describe "reasons/3" do
    test "finds a hook a call cycle attaches to :handle_params" do
      assert AttachHooks.reasons(SoundcheckFixtures.CycleAttachLive, :handle_params, hooks()) ==
               [:attach_hook]
    end

    test "every function of a call cycle reaches the hook one of them attaches" do
      # The second LiveView enters the cycle at the other function and reads
      # the result the first walk stored.
      for live <- [
            SoundcheckFixtures.CycleTailEnterLive,
            SoundcheckFixtures.CycleTailBackLive
          ] do
        assert AttachHooks.reasons(live, :handle_info, hooks()) == [:attach_hook]
        assert AttachHooks.reasons(live, :handle_event, hooks()) == []
      end
    end

    test "follows calls inside an anonymous capture" do
      assert AttachHooks.reasons(SoundcheckFixtures.AnonCaptureAttachLive, :handle_info, hooks()) ==
               [:attach_hook]
    end

    test "a cycle that attaches a non-literal stage and reaches an unreadable helper opens every stage for both reasons" do
      # The second LiveView enters the cycle at the other function and reads
      # the result the first walk stored.
      for live <- [
            SoundcheckFixtures.CycleMixedOutLive,
            SoundcheckFixtures.CycleMixedAttachLive
          ],
          stage <- [:handle_event, :handle_info, :handle_params] do
        assert AttachHooks.reasons(live, stage, hooks()) ==
                 [:attach_hook, :hook_module_unreadable]
      end
    end
  end
end
