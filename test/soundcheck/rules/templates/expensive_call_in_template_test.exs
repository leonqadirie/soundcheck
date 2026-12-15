defmodule Soundcheck.Rules.Templates.ExpensiveCallInTemplateTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Templates.ExpensiveCallInTemplate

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

  describe "ExpensiveCallInTemplate (SC309)" do
    test "fires on repo, HTTP, and sorting calls, through aliases" do
      source =
        live(~S|    <p>{Repo.aggregate(Post, :count)} {Enum.sort_by(@posts, & &1.title)}</p>|)

      assert texts(source, analyze(ExpensiveCallInTemplate, source)) == [
               "Repo.aggregate",
               "Enum.sort_by"
             ]
    end

    test "near miss: assigns and cheap calls" do
      source = live(~S|    <p>{@post_count} {Enum.map(@posts, & &1.title)}</p>|)
      assert [] = analyze(ExpensiveCallInTemplate, source)
    end
  end
end
