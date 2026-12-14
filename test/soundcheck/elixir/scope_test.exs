defmodule Soundcheck.Elixir.ScopeTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Elixir.Scope

  defp scoped(source, module_name \\ Demo) do
    {:ok, ast} = Code.string_to_quoted(source, columns: true, token_metadata: true)
    Scope.scoped(ast, module_name, Scope.root())
  end

  defp alias_ast(name), do: Code.string_to_quoted!(name)

  test "a later alias shadows an earlier one for the statements after it" do
    {scoped, final} =
      scoped(~S"""
      alias MyApp.Accounts.Hooks
      on_mount Hooks.Auth
      alias MyAppWeb.Hooks
      on_mount Hooks.Auth
      """)

    [_, {_, first}, _, {_, second}] = scoped

    assert Scope.expand_at(alias_ast("Hooks.Auth"), first) == MyApp.Accounts.Hooks.Auth
    assert Scope.expand_at(alias_ast("Hooks.Auth"), second) == MyAppWeb.Hooks.Auth
    assert Scope.aliases(final) == %{Hooks: MyAppWeb.Hooks}
  end

  test "the final alias map sees only the last alias for a name" do
    {_scoped, final} =
      scoped(~S"""
      alias MyApp.Accounts.Hooks
      alias MyAppWeb.Hooks
      """)

    assert Scope.expand(alias_ast("Hooks.Auth"), Scope.aliases(final)) == MyAppWeb.Hooks.Auth
  end

  test "each statement carries the environment after its own alias" do
    {[{_, env}], _final} = scoped("alias MyApp.Blog")

    assert Scope.expand_at(alias_ast("Blog.Post"), env) == MyApp.Blog.Post
  end

  test "an alias can build on an earlier alias" do
    {_scoped, final} =
      scoped(~S"""
      alias MyApp.Blog
      alias Blog.Post
      """)

    assert Scope.aliases(final) == %{Blog: MyApp.Blog, Post: MyApp.Blog.Post}
  end

  test "expansions return non-literal ASTs unchanged" do
    {[{_, env}], final} = scoped("alias MyApp.Blog")
    dynamic = alias_ast("unquote(mod).Post")

    assert Scope.expand_at(dynamic, env) == dynamic
    assert Scope.expand(dynamic, Scope.aliases(final)) == dynamic
    assert Scope.expand(:erlang, Scope.aliases(final)) == :erlang
  end

  test "an unknown alias expands to itself" do
    {[{_, env}], final} = scoped("alias MyApp.Blog")

    assert Scope.expand_at(alias_ast("Repo"), env) == Repo
    assert Scope.expand(alias_ast("Repo"), Scope.aliases(final)) == Repo
  end
end
