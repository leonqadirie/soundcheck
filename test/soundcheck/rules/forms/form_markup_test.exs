defmodule Soundcheck.Rules.Forms.FormMarkupTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Forms.ChangeWithoutDebounce
  alias Soundcheck.Rules.Forms.FormForChangeset
  alias Soundcheck.Rules.Forms.FormWithoutRecovery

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

  describe "FormForChangeset (SC0801)" do
    test "fires on a form built from a changeset assign" do
      source = live(~S|    <.form for={@changeset} phx-change="validate"></.form>|)
      assert texts(source, analyze(FormForChangeset, source)) == ["@changeset"]
    end

    test "near miss: a form from to_form/2" do
      assert [] = analyze(FormForChangeset, live(~S|    <.form for={@form}></.form>|))
    end
  end

  describe "ChangeWithoutDebounce (SC0802)" do
    test "fires on text-like inputs in a phx-change form" do
      source =
        live(~S'''
            <.form for={@form} phx-change="search">
              <.input field={@form[:q]} type="search" />
              <.input field={@form[:name]} />
              <textarea name="body"></textarea>
              <.input field={@form[:agree]} type="checkbox" />
            </.form>
        ''')

      assert [_search, _default_text, _textarea] = analyze(ChangeWithoutDebounce, source)
    end

    test "near miss: debounce on the input or the form, or no phx-change" do
      source =
        live(~S'''
            <.form for={@form} phx-change="search">
              <.input field={@form[:q]} type="search" phx-debounce="300" />
            </.form>
            <.form for={@form} phx-change="search" phx-debounce="blur"><.input field={@form[:a]} /></.form>
            <.form for={@form} phx-submit="save"><.input field={@form[:b]} /></.form>
        ''')

      assert [] = analyze(ChangeWithoutDebounce, source)
    end
  end

  describe "FormWithoutRecovery (SC0803)" do
    test "fires on submit forms without an id or a recovery event" do
      source =
        live(~S'''
            <.form for={@form} phx-submit="save"><.input field={@form[:a]} /></.form>
            <.form for={@form} id="b" phx-submit="save"><.input field={@form[:b]} /></.form>
            <form phx-change="validate" phx-submit="save"><input name="c" /></form>
        ''')

      assert [both, change, id] = analyze(FormWithoutRecovery, source)
      assert both.message =~ "no `id` and no `phx-change`"
      assert change.message =~ "no `phx-change`,"
      assert id.message =~ "no `id`,"
      assert id.suggestion == "Give it a stable `id`."
    end

    test "phx-auto-recover replaces neither the id nor phx-change" do
      source =
        live(~S'''
            <.form for={@form} id="a" phx-auto-recover="recover" phx-submit="save"></.form>
            <.form for={@form} phx-change="validate" phx-auto-recover="recover" phx-submit="save"></.form>
        ''')

      assert [change, id] = analyze(FormWithoutRecovery, source)
      assert change.message =~ "no `phx-change`,"
      assert id.message =~ "no `id`,"
    end

    test "near miss: recoverable, opted out, dynamic attrs, or no phx-submit" do
      source =
        live(~S'''
            <.form for={@form} id="a" phx-change="validate" phx-submit="save"></.form>
            <.form for={@form} id="b" phx-change="validate" phx-auto-recover="recover" phx-submit="save"></.form>
            <.form for={@form} phx-auto-recover="ignore" phx-submit="save"></.form>
            <.form for={@form} phx-auto-recover={"ignore"} phx-submit="save"></.form>
            <.form for={@form} phx-auto-recover={@recover} phx-submit="save"></.form>
            <.form for={@form} {@rest} phx-submit="save"></.form>
            <.form for={@form} phx-change="filter"></.form>
        ''')

      assert [] = analyze(FormWithoutRecovery, source)
    end
  end

  describe "form_tags" do
    test "SC0801, SC0802, and SC0803 skip a custom form component until form_tags lists it" do
      source =
        live(~S"""
            <.app_form for={@changeset} phx-change="validate" phx-submit="save">
              <.input field={@changeset[:title]} />
            </.app_form>
        """)

      for rule <- [FormForChangeset, ChangeWithoutDebounce, FormWithoutRecovery] do
        assert [] = analyze(rule, source)
        assert [_diagnostic] = analyze(rule, source, form_tags: [".app_form"]), inspect(rule)
      end
    end
  end
end
