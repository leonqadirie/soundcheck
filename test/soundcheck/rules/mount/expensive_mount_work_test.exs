defmodule Soundcheck.Rules.Mount.ExpensiveMountWorkTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Mount.ExpensiveMountWork

  defp mount(body) do
    """
    defmodule MyAppWeb.PostsLive do
      use MyAppWeb, :live_view
      alias MyApp.Repo

      def mount(_params, _session, socket) do
    #{body}
      end
    end
    """
  end

  describe "SC0502 ExpensiveMountWork" do
    test "fires on a Repo call in mount, through aliases" do
      source = mount("    {:ok, assign(socket, :posts, Repo.all(Post))}")
      assert [diagnostic] = analyze(ExpensiveMountWork, source)
      assert text_at(source, diagnostic.primary) == "Repo.all"
      assert diagnostic.message =~ "both the disconnected and the connected mount"
    end

    test "fires on HTTP calls" do
      assert [_diagnostic] =
               analyze(ExpensiveMountWork, mount("    Req.get!(\"/x\")\n    {:ok, socket}"))
    end

    test "near miss: closures and connected? branches" do
      for body <- [
            "    {:ok, assign_async(socket, :posts, fn -> {:ok, %{posts: Repo.all(Post)}} end)}",
            "    if connected?(socket), do: Repo.all(Post)\n    {:ok, socket}",
            "    {:ok, assign(socket, :count, Enum.count([]))}"
          ] do
        assert [] = analyze(ExpensiveMountWork, mount(body)), "expected no finding for: #{body}"
      end
    end

    test "a compound connected? condition skips what only the connected mount runs" do
      for body <- [
            "    if connected?(socket) and enabled?(), do: Repo.all(Post)\n    {:ok, socket}",
            "    if connected?(socket) and Repo.exists?(Post), do: :ok\n    {:ok, socket}"
          ] do
        assert [] = analyze(ExpensiveMountWork, mount(body)), "expected no finding for: #{body}"
      end

      source =
        mount("    if Repo.exists?(Post) and connected?(socket), do: :ok\n    {:ok, socket}")

      assert [diagnostic] = analyze(ExpensiveMountWork, source)
      assert text_at(source, diagnostic.primary) == "Repo.exists?"
    end

    test "a call must be reachable in both mounts" do
      for body <- [
            "    unless connected?(socket), do: Repo.all(Post)\n    {:ok, socket}",
            "    connected?(socket) || Repo.all(Post)\n    {:ok, socket}",
            "    if connected?(socket), do: Repo.all(Post), else: Repo.one(Post)\n    {:ok, socket}",
            "    case connected?(socket) do\n true -> Repo.all(Post)\n false -> nil\n end"
          ] do
        assert [] = analyze(ExpensiveMountWork, mount(body)), "expected no finding for: #{body}"
      end

      for body <- [
            "    if enabled?(), do: Repo.all(Post)\n    {:ok, socket}",
            "    connected?(socket) == Repo.exists?(Post)\n    {:ok, socket}",
            "    if not connected?(socket) or enabled?(), do: Repo.all(Post)\n    {:ok, socket}"
          ] do
        assert [_] = analyze(ExpensiveMountWork, mount(body)), "expected a finding for: #{body}"
      end
    end

    test "fires on context calls into the project's own modules" do
      context = {"lib/my_app/blog.ex", "defmodule MyApp.Blog do\n  def list_posts, do: []\nend\n"}
      source = mount("    {:ok, assign(socket, :posts, MyApp.Blog.list_posts())}")

      assert [diagnostic] = analyze(ExpensiveMountWork, [context, {"lib/posts_live.ex", source}])
      assert text_at(source, diagnostic.primary) == "MyApp.Blog.list_posts"

      # A dependency's function with the same shape is not a project context.
      assert [] = analyze(ExpensiveMountWork, [{"lib/posts_live.ex", source}])
    end

    test "honors expensive_modules" do
      source = mount("    MyApp.Search.run()\n    {:ok, socket}")
      assert [] = analyze(ExpensiveMountWork, source)

      assert [_diagnostic] =
               analyze(ExpensiveMountWork, source, expensive_modules: [MyApp.Search])
    end
  end
end
