defmodule Sightline.Capture.Attribution do
  @moduledoc false
  # Which unit of work does the current process belong to? (FR6, FR7)
  #
  # Each process that runs an instrumented callback keeps a stack of its open
  # units in its own process dictionary (spans nest: a disconnected mount
  # inside its request, LiveComponent updates inside render). The top of the
  # stack is mirrored into the public owners table, pid -> unit, so that
  # child processes can find their parent's unit through `$callers`.
  #
  # Everything here runs in host processes and is kept to a few process
  # dictionary operations and one ETS read or write (NFR3).

  alias Sightline.Capture.Tables

  @stack {Sightline, :unit_stack}

  @doc "Opens unit `id` for the span `prefix` in this process; returns the parent id."
  def push(id, prefix) do
    stack = Process.get(@stack, [])
    Process.put(@stack, [{id, prefix} | stack])
    :ets.insert(Tables.table(), {self(), id})

    case stack do
      [{parent, _} | _] -> parent
      [] -> nil
    end
  end

  @doc """
  Closes the innermost unit if it belongs to span `prefix` and returns its id,
  or `nil` when this process never saw the matching start (for example when
  Sightline attached in the middle of the span).

  `lv` is `{view, socket_id}` when the process is a connected LiveView: once
  its last callback closes, later queries go to a fresh "Other" unit for that
  LiveView, one per gap between callbacks.
  """
  def pop(prefix, lv) do
    case Process.get(@stack, []) do
      [{id, ^prefix} | rest] ->
        Process.put(@stack, rest)
        restore_owner(rest, lv)
        id

      _ ->
        nil
    end
  end

  defp restore_owner([{parent, _} | _], _lv), do: :ets.insert(Tables.table(), {self(), parent})

  defp restore_owner([], {view, socket_id}) do
    gap = System.unique_integer([:positive, :monotonic])
    :ets.insert(Tables.table(), {self(), {:other, gap, self(), view, socket_id}})
  end

  defp restore_owner([], nil), do: :ets.delete(Tables.table(), self())

  @doc """
  Empties this process's stack and returns the ids it held, innermost first.
  Sightline.Plug calls it when a request starts: units still open then were
  left by an earlier request on the same connection whose span never
  ended (a router pipeline that raised, DESIGN.md section 9).
  """
  def clear_stale do
    case Process.delete(@stack) do
      nil ->
        []

      [] ->
        []

      stack ->
        :ets.delete(Tables.table(), self())
        Enum.map(stack, fn {id, _prefix} -> id end)
    end
  end

  @doc """
  The owner of a query run by the current process: its own unit, else the
  unit of the nearest process in `$callers` (Task.async, Ecto's parallel
  preloader, FR7), else this process as a background owner.
  """
  def owner do
    table = Tables.table()

    case :ets.lookup(table, self()) do
      [{_, owner}] ->
        {owner, :self}

      [] ->
        case find_caller(Process.get(:"$callers", []), table) do
          nil -> {{:background, self()}, :none}
          owner -> {owner, :callers}
        end
    end
  end

  defp find_caller([], _table), do: nil

  defp find_caller([pid | rest], table) when is_pid(pid) do
    case :ets.lookup(table, pid) do
      [{_, owner}] -> owner
      [] -> find_caller(rest, table)
    end
  end

  # $callers may hold registered names in some libraries
  defp find_caller([_ | rest], table), do: find_caller(rest, table)
end
