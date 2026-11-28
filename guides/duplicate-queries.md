# Duplicate queries

A duplicate is the same query with the same parameters, run twice or more in
one unit of work. The second run returns what the first did and only costs
time.

Sightline compares parameters by a hash. It never stores the values.

## Where they come from

- Two helpers that each load the current user, a setting or a record.
- A `mount` and a `handle_params` that both load the same record.
- A function component that loads data its parent already has.

## How to fix them

Load the data once and pass it down: assign it in the LiveView, or pass it to
the helper or component as an argument.

```elixir
# instead of loading the post again in a helper
def mount(%{"id" => id}, _session, socket) do
  post = Blog.get_post!(id)
  {:ok, assign(socket, post: post, related: Blog.related_posts(post))}
end
```

## Duplicates inside an N+1

An N+1 often repeats lookups too: ten posts by three authors look up each
author more than once. Sightline reports that as one N+1, not as an N+1 plus
duplicates. Preloading fixes both.

A duplicate that also runs from somewhere else is still reported on its own.
