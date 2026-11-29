defmodule ReceiverDrop do
  defmacro discard(_ast), do: :dropped
end

defmodule ReceiverProvider do
  defmacro __using__(_) do
    quote do
      require ReceiverDrop
    end
  end
end

defmodule ReceiverProbe do
  @kernel Kernel
  def helper() do
    send(self(), :evaluated)
    :evaluated
  end

  def direct() do
    Kernel.use(ReceiverProvider)
    ReceiverDrop.discard(helper())
  end

  def attribute() do
    @kernel.use(ReceiverProvider)
    ReceiverDrop.discard(helper())
  end

  def ordinary(), do: Kernel.inspect(helper())
end

:dropped = ReceiverProbe.direct()
:dropped = ReceiverProbe.attribute()
receive do
  :evaluated -> raise "macro argument was evaluated"
after
  0 -> :ok
end

":evaluated" = ReceiverProbe.ordinary()
receive do
  :evaluated -> :ok
after
  0 -> raise "ordinary argument was skipped"
end
