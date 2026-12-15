defmodule Soundcheck.Rules.Navigation.NavigationTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Analysis.Routes
  alias Soundcheck.Diagnostic
  alias Soundcheck.Rules.Navigation.NavigateAcrossLiveSession
  alias Soundcheck.Rules.Navigation.PatchToForeignLiveView
  alias Soundcheck.Rules.Navigation.PatchWithoutHandleParams

  @fixture "test/support/fixtures/navigation.ex"

  defp fixture, do: [{@fixture, File.read!(@fixture)}]

  defp resolved(diagnostics), do: Enum.reject(diagnostics, &Diagnostic.unverifiable?/1)

  describe "PatchToForeignLiveView (SC0701)" do
    test "fires on server-side patches to routes another LiveView renders" do
      diagnostics = resolved(analyze(PatchToForeignLiveView, fixture()))
      texts = Enum.map(diagnostics, &text_at(File.read!(@fixture), &1.primary))

      assert texts == ["push_patch"]
      assert Enum.all?(diagnostics, &(&1.message =~ "SoundcheckFixtures.CounterLive"))
    end

    test "near miss: patches within the same LiveView, and client-side patch links" do
      diagnostics = resolved(analyze(PatchToForeignLiveView, fixture()))
      texts = Enum.map(diagnostics, &text_at(File.read!(@fixture), &1.primary))

      # `<.link patch="/users/2">` falls back to navigation instead of raising.
      refute "/users/2" in texts
      refute Enum.any?(diagnostics, &(&1.primary.start == {15, 31}))
      assert [_profile] = diagnostics
    end

    test "near miss: a patch to the route of the LiveView that runs the caller" do
      # The router mounts `ContactsPageLive` at `/contacts`. It runs the
      # panel's callbacks, so the panel can patch there.
      diagnostics = analyze(PatchToForeignLiveView, fixture())

      refute Enum.any?(diagnostics, &(&1.message =~ "ContactsPanelLive"))
      assert [] = Enum.filter(diagnostics, &Diagnostic.unverifiable?/1)
    end
  end

  describe "PatchWithoutHandleParams (SC0703)" do
    test "fires on patches back to a LiveView without handle_params/3" do
      diagnostics = analyze(PatchWithoutHandleParams, fixture())
      texts = Enum.map(diagnostics, &text_at(File.read!(@fixture), &1.primary))

      assert texts == ["/posts", "Phoenix.LiveView.JS.patch", "push_patch"]
      assert Enum.all?(diagnostics, &(&1.message =~ "`SoundcheckFixtures.PatchingLive`"))
    end

    test "near miss: patches to another LiveView and LiveViews with handle_params/3" do
      diagnostics = analyze(PatchWithoutHandleParams, fixture())
      texts = Enum.map(diagnostics, &text_at(File.read!(@fixture), &1.primary))

      refute "/users/2" in texts
      refute "/filters?sort=name" in texts
    end
  end

  describe "Routes" do
    test "match literal and interpolated paths against route patterns" do
      index =
        Routes.index([%{path: "/posts/:id/edit"}, %{path: "/users/:id"}, %{path: "/files/*path"}])

      {:ok, sigil_path} =
        "~p\"/posts/\#{post.id}/edit?tab=1\"" |> Code.string_to_quoted!() |> Routes.segments()

      assert [%{path: "/posts/:id/edit"}] = Routes.matching(index, sigil_path)
      assert [%{path: "/files/*path"}] = Routes.matching(index, ["files", "a", "b"])
      assert [] = Routes.matching(index, ["missing"])
      assert :error = Routes.segments({:path, [], nil})
    end

    test "a plain-string interpolation spans any number of segments" do
      routes = [
        %{path: "/projects/:id"},
        %{path: "/projects/:id/streams/:stream_id/requirements"},
        %{path: "/requirements"},
        %{path: "/projects"}
      ]

      index = Routes.index(routes)

      {:ok, segments} =
        "\"\#{stream_path(socket)}/requirements\""
        |> Code.string_to_quoted!()
        |> Routes.segments()

      assert [:any, "requirements"] = segments

      # The prefix can be empty, one segment (`/projects`), or several.
      assert [
               %{path: "/projects/:id"},
               %{path: "/projects/:id/streams/:stream_id/requirements"},
               %{path: "/requirements"}
             ] = Routes.matching(index, segments)
    end
  end

  describe "NavigateAcrossLiveSession (SC0702)" do
    test "fires on navigation into another live_session" do
      assert [_admin, _js, push] = diagnostics = analyze(NavigateAcrossLiveSession, fixture())
      texts = Enum.map(diagnostics, &text_at(File.read!(@fixture), &1.primary))

      assert texts == ["/admin", "Phoenix.LiveView.JS.navigate", "push_navigate"]

      assert push.message =~
               "from live_session :public goes to live_session :settings"
    end

    test "near miss: navigation within a session and ignored sessions" do
      diagnostics = analyze(NavigateAcrossLiveSession, fixture())
      refute Enum.any?(diagnostics, &(text_at(File.read!(@fixture), &1.primary) == "/about"))

      assert [_admin_link, _admin_js] =
               analyze(NavigateAcrossLiveSession, fixture(), ignore_sessions: [:settings])
    end
  end
end
