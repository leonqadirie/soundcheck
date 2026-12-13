defmodule Soundcheck.Analysis.CallsTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Analysis.Calls

  describe "unpipe/1" do
    test "rewrites a pipe chain into nested calls" do
      piped = quote(do: socket |> assign(:a, 1) |> Helpers.load(opts))
      assert Calls.unpipe(piped) == quote(do: Helpers.load(assign(socket, :a, 1), opts))
    end

    test "rewrites pipes nested in other expressions" do
      piped = quote(do: {:ok, socket |> assign(:a, 1)})
      assert Calls.unpipe(piped) == quote(do: {:ok, assign(socket, :a, 1)})
    end

    test "keeps the piped call's metadata" do
      {:ok, piped} = Code.string_to_quoted("socket |> assign(:a, 1)", columns: true)
      assert {:assign, meta, [_socket, :a, 1]} = Calls.unpipe(piped)
      assert meta[:column] == 11
    end

    test "leaves a pipe into a bare name" do
      piped = Code.string_to_quoted!("socket |> helper")
      assert Calls.unpipe(piped) == piped
    end
  end
end
