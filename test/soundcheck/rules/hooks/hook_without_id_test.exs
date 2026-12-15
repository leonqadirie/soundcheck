defmodule Soundcheck.Rules.Hooks.HookWithoutIdTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Hooks.HookWithoutId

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

  describe "HookWithoutId (SC1003)" do
    test "fires on an HTML element with phx-hook and no id" do
      source = live(~S|    <div phx-hook="Chart"></div>|)
      assert texts(source, analyze(HookWithoutId, source)) == [~S|<div phx-hook="Chart">|]
    end

    test "near miss: an id, spread attributes, and component calls" do
      source =
        live(~S"""
            <div id={@id} phx-hook="Chart"></div>
            <div {@rest} phx-hook="Chart"></div>
            <.chart phx-hook="Chart" />
        """)

      assert [] = analyze(HookWithoutId, source)
    end

    test "reads keyword attributes; form input helpers carry the field's id" do
      file = "test/support/fixtures/keyword_attrs.ex"
      source = File.read!(file)

      assert [tag] = analyze(HookWithoutId, [{file, source}])
      assert text_at(source, tag.primary) == "tag"
      assert tag.message =~ "`<span>`"
    end
  end
end
