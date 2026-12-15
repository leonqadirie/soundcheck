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

  describe "ClickOnNonInteractiveElement (SC0901)" do
    test "fires on phx-click on a div without role or keyboard support" do
      source = live(~S|    <div phx-click="open">Details</div>|)
      assert [diagnostic] = analyze(ClickOnNonInteractiveElement, source)
      assert text_at(source, diagnostic.primary) == ~S|<div phx-click="open">|
    end

    test "names each missing piece, and phx-window-keydown supplies none" do
      source =
        live(~S'''
            <div phx-click="open" role="button">a</div>
            <div phx-click="open" tabindex="0" phx-window-keydown="open">b</div>
        ''')

      assert [role_only, window_key] = analyze(ClickOnNonInteractiveElement, source)

      assert role_only.message =~
               "add a `tabindex` and a `phx-keydown` or `phx-keyup` handler."

      assert window_key.message =~
               "add a `role` and a `phx-keydown` or `phx-keyup` handler."
    end

    test "near miss: buttons, divs with role, tabindex, and a key handler, and spreads" do
      source =
        live(~S'''
            <button phx-click="open">a</button>
            <div phx-click="open" role="button" tabindex="0" phx-keydown="open" phx-key="Enter">b</div>
            <span phx-click="open" role="button" tabindex="0" phx-keyup="open">c</span>
            <div phx-click="open" {@rest}>d</div>
        ''')

      assert [] = analyze(ClickOnNonInteractiveElement, source)
    end
  end
end
