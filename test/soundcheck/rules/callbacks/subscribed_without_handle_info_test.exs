defmodule Soundcheck.Rules.Callbacks.SubscribedWithoutHandleInfoTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Callbacks.SubscribedWithoutHandleInfo

  @fixture "test/support/fixtures/navigation.ex"

  defp fixture, do: [{@fixture, File.read!(@fixture)}]

  describe "SubscribedWithoutHandleInfo (SC0601)" do
    test "fires on a subscribing LiveView without handle_info/2" do
      assert [diagnostic] = analyze(SubscribedWithoutHandleInfo, fixture())
      assert text_at(File.read!(@fixture), diagnostic.primary) == "Phoenix.PubSub.subscribe"
      assert diagnostic.message =~ "SoundcheckFixtures.SubscriberLive"
    end

    test "near miss: any handle_info/2 clause, even a catch-all" do
      catch_all = "test/support/fixtures/messages.ex"
      assert [] = analyze(SubscribedWithoutHandleInfo, [{catch_all, File.read!(catch_all)}])
    end
  end
end
