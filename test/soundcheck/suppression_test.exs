defmodule Soundcheck.SuppressionTest do
  use Soundcheck.CheckCase, async: false

  alias Soundcheck.Rules.Assigns.UndeclaredComponentAttr
  alias Soundcheck.Suppression

  describe "directives/1" do
    test "reads Elixir, HEEx, and JavaScript comments with reasons" do
      source = """
      # soundcheck:disable-next-line SC0101 -- pushed by a widget
      <%!-- soundcheck:disable-line SC01xx, UndefinedHook -- registered elsewhere --%>
      // soundcheck:disable-file SC0103
      plain line
      """

      fields = &Map.take(&1, [:scope, :line, :column, :selectors, :reason])

      assert Enum.map(Suppression.directives(source), fields) == [
               %{
                 scope: :next_line,
                 line: 1,
                 column: 3,
                 selectors: ["SC0101"],
                 reason: "pushed by a widget"
               },
               %{
                 scope: :line,
                 line: 2,
                 column: 7,
                 selectors: ["SC01xx", "UndefinedHook"],
                 reason: "registered elsewhere"
               },
               %{scope: :file, line: 3, column: 4, selectors: ["SC0103"], reason: nil}
             ]
    end

    test "ends a directive at its comment's terminator" do
      for {source, reason} <- [
            {~S|<%!-- soundcheck:disable-line SC0101 --%> <button phx-click="a" />|, nil},
            {~S|<%!-- soundcheck:disable-line SC0101 -- a widget --%><b>-- x --%></b>|,
             "a widget"},
            {~S|<%# soundcheck:disable-line SC0101 %><button />|, nil},
            {~S|<!-- soundcheck:disable-line SC0101 -- a widget --><button />|, "a widget"},
            {~S|/* soundcheck:disable-line SC0101 */ Hooks.Old = {}|, nil},
            {~S|# soundcheck:disable-line SC0101 -- a widget|, "a widget"}
          ] do
        assert [%{selectors: ["SC0101"], reason: ^reason} = directive] =
                 Suppression.directives(source)

        text = String.slice(source, directive.column - 1, directive.length)

        assert text ==
                 "soundcheck:disable-line SC0101" <> if(reason, do: " -- a widget", else: "")
      end
    end

    test "reads every comment on a line" do
      source =
        "<%!-- soundcheck:disable-line SC0101 --%><p /><%!-- soundcheck:disable-next-line SC0203 --%>"

      assert [%{scope: :line, selectors: ["SC0101"]}, %{scope: :next_line, selectors: ["SC0203"]}] =
               Suppression.directives(source)
    end

    test "reads a directive without selectors" do
      assert [%{selectors: [], reason: "why"}] =
               Suppression.directives("# soundcheck:disable-next-line -- why")
    end

    test "in Elixir files, reads comments and ~H bodies but not docs or strings" do
      source = ~S'''
      defmodule MyApp.Docs do
        @moduledoc """
        # soundcheck:disable-file SC01xx
        """

        @hint "# soundcheck:disable-line SC0101"

        # soundcheck:disable-next-line SC0203
        def card(assigns) do
          ~H"""
          <%!-- soundcheck:disable-next-line SC0204 --%>
          <p>{@title}</p>
          """
        end
      end
      '''

      assert [%{line: 8, selectors: ["SC0203"]}, %{line: 11, selectors: ["SC0204"]}] =
               Suppression.directives(source, "lib/my_app/docs.ex")
    end

    test "in files other than Elixir, reads every line" do
      assert [%{line: 1}] =
               Suppression.directives(~S|"// soundcheck:disable-file SC0103"|, "assets/js/app.js")
    end
  end

  describe "selectors" do
    setup do
      %{
        diagnostic: %Soundcheck.Diagnostic{
          rule: Soundcheck.Rules.Hooks.UndefinedHook,
          id: "SC1001",
          message: "",
          primary: Soundcheck.Span.new("x", {1, 1}, {1, 2}),
          anchor: nil
        }
      }
    end

    test "match ids, family wildcards, and short names", %{diagnostic: diagnostic} do
      assert Suppression.matches?("SC1001", diagnostic)
      assert Suppression.matches?("SC10xx", diagnostic)
      assert Suppression.matches?("SC1xxx", diagnostic)
      assert Suppression.matches?("UndefinedHook", diagnostic)
      refute Suppression.matches?("SC02xx", diagnostic)
      refute Suppression.matches?("SC100", diagnostic)
    end

    test "a wildcard matches only ids with one digit per x", %{diagnostic: hook} do
      event = %{hook | rule: Soundcheck.Rules.Events.UnhandledEvent, id: "SC0101"}

      assert Suppression.matches?("SC01xx", event)
      refute Suppression.matches?("SC01xx", hook)
      refute Suppression.matches?("SC10xx", event)
    end
  end

  @tag :tmp_dir
  test "a HEEx comment suppresses a finding on the next line, through Credo", %{tmp_dir: tmp_dir} do
    source = ~S'''
    defmodule MyAppWeb.Components do
      use Phoenix.Component

      attr :title, :string

      def card(assigns) do
        ~H"""
        <h2>{@subtitle}</h2>
        <%!-- soundcheck:disable-next-line SC0203 -- passed by a legacy caller --%>
        <p>{@footer}</p>
        """
      end
    end
    '''

    file = Path.join(tmp_dir, "components.ex")
    File.write!(file, source)

    assert [issue] =
             run_check(UndeclaredComponentAttr, [{file, source}], file, excluded_paths: [])

    assert issue.message =~ "@subtitle"
  end

  @tag :tmp_dir
  test "an Elixir file directive suppresses every matching finding", %{tmp_dir: tmp_dir} do
    source = ~S'''
    # soundcheck:disable-file UndeclaredComponentAttr
    defmodule MyAppWeb.Components do
      use Phoenix.Component

      attr :title, :string
      def card(assigns), do: ~H"<h2>{@subtitle}</h2>"
    end
    '''

    file = Path.join(tmp_dir, "components.ex")
    File.write!(file, source)

    assert [] = run_check(UndeclaredComponentAttr, [{file, source}], file, excluded_paths: [])
  end
end
