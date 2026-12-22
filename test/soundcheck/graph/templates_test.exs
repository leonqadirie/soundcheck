defmodule Soundcheck.Graph.TemplatesTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Elixir.ModuleIndex
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.Templates

  @moduletag :tmp_dir

  defp modules(file, source) do
    {:ok, input} = Input.parse(file, source)
    ModuleIndex.modules(input.ast, source, file)
  end

  test "names an embedded template's owner after its file", %{tmp_dir: tmp_dir} do
    file = Path.join(tmp_dir, "pages.ex")

    source = """
    defmodule Demo.Pages do
      use Phoenix.Component
      embed_templates "pages/*"
    end
    """

    File.mkdir_p!(Path.join(tmp_dir, "pages"))
    File.write!(Path.join(tmp_dir, "pages/landing_page.html.heex"), "<h1>Welcome</h1>\n")

    assert {[%{origin: :file, owner: {Demo.Pages, :landing_page}}], []} =
             Templates.load(modules(file, source))
  end

  test "applies embed_templates' :root and :suffix options", %{tmp_dir: tmp_dir} do
    file = Path.join(tmp_dir, "web/pages.ex")

    source = """
    defmodule Demo.Pages do
      use Phoenix.Component
      embed_templates "*", root: "../templates", suffix: "_page"
    end
    """

    File.mkdir_p!(Path.join(tmp_dir, "templates"))
    template = Path.join(tmp_dir, "templates/about.html.heex")
    File.write!(template, "<h1>About</h1>\n")

    assert {[%{file: ^template, owner: {Demo.Pages, :about_page}}], []} =
             Templates.load(modules(file, source))
  end

  test "keeps distinct owners in module order even when patterns overlap", %{tmp_dir: tmp_dir} do
    File.mkdir_p!(Path.join(tmp_dir, "shared"))
    template = Path.join(tmp_dir, "shared/card.html.heex")
    File.write!(template, ~s(<div phx-click="open">Card</div>\n))

    source = """
    defmodule Demo.First do
      use Phoenix.Component
      embed_templates "shared/*"
      embed_templates "shared/card*"
    end

    defmodule Demo.Second do
      use Phoenix.Component
      embed_templates "shared/*"
    end
    """

    entries = modules(Path.join(tmp_dir, "pages.ex"), source)

    assert {[first, second], []} = Templates.load(entries)
    assert %{file: ^template, owner: {Demo.First, :card}} = first
    assert %{file: ^template, owner: {Demo.Second, :card}} = second
    assert first.root == second.root
    assert Templates.load(Enum.reverse(entries)) == {[second, first], []}
  end

  test "a LiveView or LiveComponent without render/1 picks up its colocated template", %{
    tmp_dir: tmp_dir
  } do
    source = """
    defmodule Demo.PostLive do
      use Phoenix.LiveView
    end

    defmodule Demo.Other.PostLive do
      use Phoenix.LiveView
      def render(assigns), do: ~H"<div />"
    end

    defmodule Demo.Widget.PostLive do
      use Phoenix.LiveComponent
    end

    defmodule Demo.Pages.PostLive do
      use Phoenix.Component
    end
    """

    template = Path.join(tmp_dir, "post_live.html.heex")
    File.write!(template, "<h1>Post</h1>")

    assert {[
              %{file: ^template, owner: {Demo.PostLive, :render}},
              %{file: ^template, owner: {Demo.Widget.PostLive, :render}}
            ], []} =
             Templates.load(modules(Path.join(tmp_dir, "views.ex"), source))
  end

  test "reports a broken colocated symlink as unreadable", %{tmp_dir: tmp_dir} do
    template = Path.join(tmp_dir, "post_live.html.heex")
    File.ln_s!(Path.join(tmp_dir, "missing.heex"), template)
    source = "defmodule Demo.PostLive do\n  use Phoenix.LiveView\nend"

    assert {[], [^template]} = Templates.load(modules(Path.join(tmp_dir, "post_live.ex"), source))
  end
end
