defmodule Soundcheck.Rules.Components.LiveComponentCallsTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Components.InvalidLiveComponent
  alias Soundcheck.Rules.Components.InvalidLiveRender
  alias Soundcheck.Rules.Components.LiteralLiveComponentIdInLoop

  defp live(template) do
    """
    defmodule MyAppWeb.PostLive do
      use MyAppWeb, :live_view
      alias MyApp.Repo

      def render(assigns) do
        ~H\"\"\"
    #{template}
        \"\"\"
      end
    end
    """
  end

  defp texts(source, diagnostics), do: Enum.map(diagnostics, &text_at(source, &1.primary))

  describe "InvalidLiveComponent (SC1201)" do
    test "fires on missing id or module, and on modules that are not LiveComponents" do
      source =
        live(~S"""
            <.live_component module={SoundcheckFixtures.EventsComponent} />
            <.live_component id="x" />
            <.live_component module={SoundcheckFixtures.EventsLive} id="x" />
            <.live_component module={SoundcheckFixtures.Policy} id="x" />
        """)

      messages = Enum.map(analyze(InvalidLiveComponent, source), & &1.message)

      assert [no_id, no_module, view, plain] = messages
      assert no_id =~ "has no `id`"
      assert no_module =~ "has no `module`"
      assert view =~ "`SoundcheckFixtures.EventsLive`, a LiveView"
      assert plain =~ "`SoundcheckFixtures.Policy`, which is not a LiveComponent"
    end

    test "near miss: complete calls, spreads, dynamic and unloadable modules" do
      source =
        live(~S"""
            <.live_component module={SoundcheckFixtures.EventsComponent} id="panel" />
            <.live_component {@component} />
            <.live_component module={MyAppWeb.NotCompiled} id="x" />
            <.live_component module={@module} id="x" />
        """)

      assert [] = analyze(InvalidLiveComponent, source)
    end
  end

  describe "InvalidLiveRender (SC1202)" do
    test "fires on nested renders without an id or of a module that is not a LiveView" do
      source =
        live(~S"""
            {live_render(@socket, SoundcheckFixtures.EventsLive)}
            {live_render(@socket, SoundcheckFixtures.EventsLive, session: %{})}
            {live_render(@socket, SoundcheckFixtures.EventsComponent, id: "c")}
        """)

      assert [no_id, no_id_opts, component] =
               Enum.map(analyze(InvalidLiveRender, source), & &1.message)

      assert no_id =~ "passes no `:id`"
      assert no_id_opts =~ "passes no `:id`"
      assert component =~ "`SoundcheckFixtures.EventsComponent`, a LiveComponent"
    end

    test "near miss: an id, conn renders, and dynamic options" do
      source =
        live(~S"""
            {live_render(@socket, SoundcheckFixtures.EventsLive, id: "events")}
            {live_render(@conn, SoundcheckFixtures.EventsLive)}
            {live_render(@socket, SoundcheckFixtures.EventsLive, @opts)}
        """)

      assert [] = analyze(InvalidLiveRender, source)
    end
  end

  describe "LiteralLiveComponentIdInLoop (SC1203)" do
    test "fires on literal ids under :for and inside for blocks" do
      source =
        live(~S"""
            <.live_component :for={post <- @posts} module={PostComponent} id="post" post={post} />
            <ul :for={post <- @posts}>
              <.live_component module={PostComponent} id={:row} post={post} />
            </ul>
            <%= for post <- @posts do %>
              <.live_component module={PostComponent} id={"card"} post={post} />
            <% end %>
        """)

      assert texts(source, analyze(LiteralLiveComponentIdInLoop, source)) == [
               "post",
               ":row",
               ~S|"card"|
             ]
    end

    test "near miss: ids from the loop item, and literal ids outside loops" do
      source =
        live(~S"""
            <.live_component :for={post <- @posts} module={PostComponent} id={"post-#{post.id}"} />
            <.live_component :for={post <- @posts} module={PostComponent} id={post.id} />
            <.live_component module={PostComponent} id="header" />
            <.live_component :for={widget <- @widgets} module={widget.module} id="widget" />
        """)

      assert [] = analyze(LiteralLiveComponentIdInLoop, source)
    end
  end
end
