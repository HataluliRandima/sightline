defmodule Sightline.Toolbar.Editor do
  @moduledoc false
  # FR20: links that open a call site in the developer's editor, following
  # the PLUG_EDITOR convention of Phoenix's error page (Plug.Debugger):
  # __FILE__ is the absolute path, __RELATIVEFILE__ the path as compiled,
  # __LINE__ the line. For example:
  #
  #     PLUG_EDITOR="vscode://file/__FILE__:__LINE__"

  @doc "The PLUG_EDITOR template, or nil when it is not set."
  def template do
    case System.get_env("PLUG_EDITOR") do
      nil -> nil
      "" -> nil
      template -> template
    end
  end

  @doc "The link for `file` and `line`, or nil."
  def url(nil, _file, _line), do: nil
  def url(_template, nil, _line), do: nil

  def url(template, file, line) when is_binary(template) and is_binary(file) do
    template
    |> :binary.replace("__FILE__", URI.encode(Path.expand(file)), [:global])
    |> :binary.replace("__RELATIVEFILE__", URI.encode(file), [:global])
    |> :binary.replace("__LINE__", to_string(line || 1), [:global])
  end
end
