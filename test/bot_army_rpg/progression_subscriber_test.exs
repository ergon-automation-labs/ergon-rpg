defmodule BotArmyRpg.ProgressionSubscriberTest do
  use ExUnit.Case, async: true

  alias BotArmyRpg.LootEngine
  alias BotArmyRpg.ProgressionSubscriber

  @report "events.wife_care.self_report.recorded"

  test "a self-report earns what the house said, capped, and drops no loot" do
    assert {:ok, 10, nil} =
             ProgressionSubscriber.event_to_xp(@report, %{"payload" => %{"xp" => 10}})

    assert {:ok, 20, nil} =
             ProgressionSubscriber.event_to_xp(@report, %{"payload" => %{"xp" => 9000}})

    assert LootEngine.generate(nil, "normal") == nil
  end

  test "a report worth nothing awards nothing" do
    for payload <- [%{"xp" => 0}, %{"xp" => "10"}, %{}] do
      assert {:error, {:nothing_earned, _}} =
               ProgressionSubscriber.event_to_xp(@report, %{"payload" => payload})
    end
  end
end
