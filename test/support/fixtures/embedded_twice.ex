# Two LiveViews render one template file. Each owns the template: its
# events resolve against that LiveView's handlers.

defmodule SoundcheckFixtures.EmbeddedTwiceHandlesLive do
  @moduledoc false
  use Phoenix.LiveView

  embed_templates "embedded_twice/*"

  def handle_event("shared-open", _params, socket), do: {:noreply, socket}
end

defmodule SoundcheckFixtures.EmbeddedTwiceMissesLive do
  @moduledoc false
  use Phoenix.LiveView

  embed_templates "embedded_twice/*"
end
