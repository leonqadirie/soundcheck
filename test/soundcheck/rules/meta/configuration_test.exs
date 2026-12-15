defmodule Soundcheck.Rules.Meta.ConfigurationTest do
  use Soundcheck.CheckCase, async: false

  alias Soundcheck.Rules.Meta.Configuration

  @fixture "test/support/fixtures/messages.ex"

  defp fixture, do: [{@fixture, File.read!(@fixture)}]

  describe "Configuration (SC0000)" do
    test "reports LiveViews that cannot be loaded or carry no debug info" do
      source = """
      defmodule NotCompiledLive do
        use Phoenix.LiveView
      end
      """

      diagnostics = analyze(Configuration, [{"lib/not_compiled_live.ex", source} | fixture()])
      messages = Enum.map(diagnostics, & &1.message)

      assert Enum.any?(messages, &(&1 =~ "Could not load `NotCompiledLive`"))

      assert Enum.any?(
               messages,
               &(&1 =~ "`SoundcheckFixtures.NoDebugInfoLive` was compiled without debug info")
             )

      assert [_not_loadable, _no_debug_info] = diagnostics
    end

    test "stays silent for compiled modules" do
      assert [] =
               analyze(Configuration, [
                 {"test/support/fixtures/live.ex", File.read!("test/support/fixtures/live.ex")}
               ])
    end
  end
end
