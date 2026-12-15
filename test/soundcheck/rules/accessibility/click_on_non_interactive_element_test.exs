defmodule Soundcheck.Rules.Accessibility.ClickOnNonInteractiveElementTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Accessibility.ClickOnNonInteractiveElement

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

  describe "ClickOnNonInteractiveElement (SC901)" do
    test "fires on phx-click on a div without role or keyboard support" do
      source = live(~S|    <div phx-click="open">Details</div>|)
      assert [diagnostic] = analyze(ClickOnNonInteractiveElement, source)
      assert text_at(source, diagnostic.primary) == ~S|<div phx-click="open">|
    end

    test "near miss: buttons, and divs with role, tabindex, or key handlers" do
      source =
        live(~S'''
            <button phx-click="open">a</button>
            <div phx-click="open" role="button" tabindex="0" phx-keydown="open" phx-key="Enter">b</div>
            <div phx-click="open" tabindex="0">c</div>
        ''')

      assert [] = analyze(ClickOnNonInteractiveElement, source)
    end
  end
end
