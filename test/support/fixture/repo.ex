defmodule Fixture.Repo do
  @moduledoc false
  # `stacktrace: true` (FR8) is set in the runtime config, Fixture.DB.repo_config/1
  @db System.get_env("SIGHTLINE_DB", "sqlite")
  use Ecto.Repo, otp_app: :sightline, adapter: Fixture.DB.adapter()
  def __mix_recompile__?, do: System.get_env("SIGHTLINE_DB", "sqlite") != @db
end

defmodule Fixture.RepoNoStack do
  @moduledoc false
  # Same database, `stacktrace: false`: FR8's "without it" case.
  @db System.get_env("SIGHTLINE_DB", "sqlite")
  use Ecto.Repo, otp_app: :sightline, adapter: Fixture.DB.adapter()
  def __mix_recompile__?, do: System.get_env("SIGHTLINE_DB", "sqlite") != @db
end
