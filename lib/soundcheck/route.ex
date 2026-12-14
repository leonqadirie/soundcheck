defmodule Soundcheck.Route do
  @moduledoc false

  @type mount_hook :: {module(), term()}

  @enforce_keys [:path, :verb, :live_view, :action, :live_session, :on_mount]
  defstruct [:path, :verb, :live_view, :action, :live_session, :on_mount]

  @type t :: %__MODULE__{
          path: String.t(),
          verb: atom(),
          live_view: module(),
          action: atom() | nil,
          live_session: atom(),
          on_mount: [mount_hook()]
        }
end
