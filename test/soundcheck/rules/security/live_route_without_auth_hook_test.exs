defmodule Soundcheck.Rules.Security.LiveRouteWithoutAuthHookTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Security.LiveRouteWithoutAuthHook

  @fixture "test/support/fixtures/navigation.ex"

  defp fixture, do: [{@fixture, File.read!(@fixture)}]

  describe "LiveRouteWithoutAuthHook (SC0402)" do
    test "fires on live routes without an auth hook, at the live declaration" do
      diagnostics = analyze(LiveRouteWithoutAuthHook, fixture())
      paths = Enum.map(diagnostics, &(&1.message |> String.split("`") |> Enum.at(1)))

      # `/users/:id` renders CounterLive, defined outside the analyzed sources.
      assert paths == [
               "/posts",
               "/posts/:id/edit",
               "/filters",
               "/contacts",
               "/",
               "/about",
               "/preview",
               "/members"
             ]

      assert Enum.all?(diagnostics, &(text_at(File.read!(@fixture), &1.primary) == "live"))
    end

    test "an auth hook that never halts protects nothing" do
      diagnostics = analyze(LiveRouteWithoutAuthHook, fixture())

      assert [members] = Enum.filter(diagnostics, &(&1.message =~ "`/members`"))

      assert members.message =~
               "runs only auth hooks that never halt (`SoundcheckFixtures.UserAuth` :mount_current_user)"
    end

    test "names the protected route of a LiveView also served without auth" do
      diagnostics = analyze(LiveRouteWithoutAuthHook, fixture())

      assert [preview] = Enum.filter(diagnostics, &(&1.message =~ "`/preview`"))
      assert preview.message =~ "also served at `/admin` behind live_session :admin"
    end

    test "near miss: session hooks, module hooks, and public_paths" do
      diagnostics =
        analyze(LiveRouteWithoutAuthHook, fixture(),
          public_paths: [~r/^\/(posts|users|filters|contacts|preview|members)/, "/"]
        )

      assert [diagnostic] = diagnostics
      assert diagnostic.message =~ "`/about`"
    end

    test ":auto stays silent when no route uses an auth hook" do
      router = """
      defmodule SoundcheckFixtures.NavigationRouter do
        use Phoenix.Router
      end

      defmodule SoundcheckFixtures.PatchingLive do
      end
      """

      assert [] = analyze(LiveRouteWithoutAuthHook, router)
      assert [_ | _] = analyze(LiveRouteWithoutAuthHook, router, auth_hooks: [MyApp.Auth])
    end
  end
end
