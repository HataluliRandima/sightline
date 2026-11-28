defmodule Quickstart.Application do
  @moduledoc false
  use Application

  def start(_type, _args) do
    children = [
      Quickstart.Repo,
      {Phoenix.PubSub, name: Quickstart.PubSub},
      QuickstartWeb.Endpoint
    ]

    with {:ok, pid} <- Supervisor.start_link(children, strategy: :one_for_one) do
      Quickstart.Repo.seed!()
      {:ok, {_ip, port}} = QuickstartWeb.Endpoint.server_info(:http)
      IO.puts("QUICKSTART_PORT=#{port}")
      {:ok, pid}
    end
  end
end

defmodule Quickstart.Repo do
  use Ecto.Repo, otp_app: :quickstart, adapter: Ecto.Adapters.SQLite3

  def seed! do
    query!("CREATE TABLE IF NOT EXISTS posts (id INTEGER PRIMARY KEY, title TEXT)")

    query!(
      "CREATE TABLE IF NOT EXISTS comments (id INTEGER PRIMARY KEY, post_id INTEGER, body TEXT)"
    )

    query!("DELETE FROM comments")
    query!("DELETE FROM posts")

    for i <- 1..5 do
      query!("INSERT INTO posts (id, title) VALUES (?, ?)", [i, "post #{i}"])

      for j <- 1..2,
          do: query!("INSERT INTO comments (post_id, body) VALUES (?, ?)", [i, "c#{j}"])
    end
  end
end

defmodule Quickstart.Post do
  use Ecto.Schema

  schema "posts" do
    field :title, :string
    has_many :comments, Quickstart.Comment
  end
end

defmodule Quickstart.Comment do
  use Ecto.Schema

  schema "comments" do
    field :body, :string
    belongs_to :post, Quickstart.Post
  end
end

defmodule QuickstartWeb.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_root_layout, html: {QuickstartWeb.Layouts, :root}
  end

  scope "/" do
    pipe_through :browser
    live "/", QuickstartWeb.PostsLive
  end
end

defmodule QuickstartWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :quickstart

  @session_options [store: :cookie, key: "_quickstart", signing_salt: "quickstart"]

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]]

  plug Plug.Static, at: "/assets", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)

  plug Plug.Static,
    at: "/assets",
    from: {:phoenix_live_view, "priv/static"},
    only: ~w(phoenix_live_view.min.js)

  if code_reloading? do
    plug Phoenix.CodeReloader
    # from README.md
    __SIGHTLINE_PLUG__
  end

  plug Plug.Session, @session_options
  plug QuickstartWeb.Router
end

defmodule QuickstartWeb.ErrorHTML do
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end

defmodule QuickstartWeb.Layouts do
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="csrf-token" content={Phoenix.Controller.get_csrf_token()} />
        <title>Quickstart</title>
        <script src="/assets/phoenix.min.js"></script>
        <script src="/assets/phoenix_live_view.min.js"></script>
        <script>
          document.addEventListener("DOMContentLoaded", function () {
            var token = document.querySelector("meta[name='csrf-token']").getAttribute("content");
            window.liveSocket = new LiveView.LiveSocket("/live", Phoenix.Socket, {params: {_csrf_token: token}});
            window.liveSocket.connect();
          });
        </script>
      </head>
      <body>
        <%= @inner_content %>
      </body>
    </html>
    """
  end
end

defmodule QuickstartWeb.PostsLive do
  # No on_mount hook: FR1's setup is the dependency and the plug only.
  use Phoenix.LiveView

  alias Quickstart.{Post, Repo}

  def mount(_params, _session, socket) do
    posts = Repo.all(Post)
    # an N+1: comments loaded one post at a time
    posts = Enum.map(posts, &Repo.preload(&1, :comments))
    {:ok, assign(socket, posts: posts, result: nil)}
  end

  def handle_event("reload", _params, socket) do
    posts = Enum.map(socket.assigns.posts, &Repo.preload(&1, :comments, force: true))
    {:noreply, assign(socket, posts: posts, result: length(posts))}
  end

  def render(assigns) do
    ~H"""
    <div>
      <button id="load-authors" phx-click="reload">Reload comments</button>
      <p :for={post <- @posts}><%= post.title %> (<%= length(post.comments) %>)</p>
      <span id="result"><%= inspect(@result) %></span>
    </div>
    """
  end
end
