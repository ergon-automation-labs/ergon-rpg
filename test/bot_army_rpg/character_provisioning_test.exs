defmodule BotArmyRpg.CharacterProvisioningTest do
  use ExUnit.Case
  @moduletag :handlers

  import Mox

  alias BotArmyRpg.CharacterProvisioning

  setup :verify_on_exit!

  setup do
    Application.put_env(:bot_army_rpg, :character_store, BotArmyRpg.CharacterStoreMock)
    Application.put_env(:bot_army_rpg, :theme_store, BotArmyRpg.ThemeStoreMock)

    on_exit(fn ->
      Application.delete_env(:bot_army_rpg, :character_store)
      Application.delete_env(:bot_army_rpg, :theme_store)
    end)

    :ok
  end

  describe "ensure_user_character/3" do
    @tenant_of_hers "00000000-0000-0000-0000-000000000001"
    @her "00000000-0000-0000-0000-000000000002"

    test "starts one at level 1 when there is none" do
      BotArmyRpg.ThemeStoreMock
      |> expect(:get_current, fn @tenant_of_hers -> {:ok, %{"setting" => "fantasy"}} end)

      BotArmyRpg.CharacterStoreMock
      |> expect(:get_by_user_id, fn @tenant_of_hers, @her -> {:error, :not_found} end)
      |> expect(:create, fn payload -> {:ok, payload} end)

      assert {:ok, %{"name" => "Abby", "level" => 1, "user_id" => @her}} =
               CharacterProvisioning.ensure_user_character(@her, @tenant_of_hers, "Abby")
    end

    test "never makes a second one, and never on a failed read" do
      for answer <- [{:ok, %{"id" => "c1"}}, {:error, :timeout}] do
        expect(BotArmyRpg.CharacterStoreMock, :get_by_user_id, fn _tenant, _user -> answer end)

        assert answer ==
                 CharacterProvisioning.ensure_user_character(@her, @tenant_of_hers, "Abby")
      end
    end
  end

  describe "ensure_bot_character/2" do
    test "returns existing character when found" do
      tenant = "00000000-0000-0000-0000-000000000001"
      bot_id = "gtd_bot"

      existing = %{
        "id" => Ecto.UUID.generate(),
        "bot_id" => bot_id,
        "tenant_id" => tenant,
        "name" => "The Archivist"
      }

      BotArmyRpg.CharacterStoreMock
      |> expect(:get_by_bot_id, fn ^tenant, ^bot_id -> {:ok, existing} end)

      assert {:ok, ^existing} = CharacterProvisioning.ensure_bot_character(bot_id, tenant)
    end

    test "creates character when not found" do
      tenant = "00000000-0000-0000-0000-000000000001"
      bot_id = "gtd_bot"

      created = %{
        "id" => Ecto.UUID.generate(),
        "bot_id" => bot_id,
        "tenant_id" => tenant,
        "name" => "The Archivist",
        "race" => "Human",
        "class" => "Scheduler"
      }

      BotArmyRpg.ThemeStoreMock
      |> expect(:get_current, fn ^tenant -> {:ok, %{"setting" => "fantasy"}} end)

      BotArmyRpg.CharacterStoreMock
      |> expect(:get_by_bot_id, fn ^tenant, ^bot_id -> {:error, :not_found} end)
      |> expect(:create, fn payload ->
        assert payload["bot_id"] == bot_id
        assert payload["tenant_id"] == tenant
        assert payload["name"] == "The Lorekeeper"
        assert payload["race"] == "Human"
        assert payload["class"] == "Scheduler"
        {:ok, created}
      end)

      assert {:ok, ^created} = CharacterProvisioning.ensure_bot_character(bot_id, tenant)
    end
  end

  describe "a character is named from the soul, whichever key the soul is stored under" do
    defmodule SoulKeyedBare do
      def get("companion"), do: {:ok, %{config: %{"identity" => %{"name" => "Eir"}}}}
      def get(_), do: {:ok, nil}
    end

    defmodule SoulDown do
      def get(_), do: raise("memory service unreachable")
    end

    setup do
      on_exit(fn -> Application.delete_env(:bot_army_rpg, :soul) end)
    end

    test "companion_bot finds the soul stored as companion" do
      Application.put_env(:bot_army_rpg, :soul, SoulKeyedBare)
      assert CharacterProvisioning.bot_character_name("companion_bot", nil) == "Eir"
    end

    test "the key the bot gave is tried first, then the bare name" do
      assert CharacterProvisioning.soul_keys("companion_bot") == ["companion_bot", "companion"]
      assert CharacterProvisioning.soul_keys("bot_army_gtd") == ["bot_army_gtd", "gtd"]
      assert CharacterProvisioning.soul_keys("synapse") == ["synapse"]
    end

    test "an unreachable soul service falls back to the bot's own name" do
      Application.put_env(:bot_army_rpg, :soul, SoulDown)
      assert CharacterProvisioning.bot_character_name("companion_bot", nil) == "Companion Bot"
    end
  end

  describe "stats follow the current theme" do
    @tenant "00000000-0000-0000-0000-000000000001"

    defp stats_made_under(theme_reply) do
      BotArmyRpg.ThemeStoreMock
      |> expect(:get_current, fn @tenant -> theme_reply end)

      BotArmyRpg.CharacterStoreMock
      |> expect(:get_by_bot_id, fn @tenant, "companion" -> {:error, :not_found} end)
      |> expect(:create, fn payload ->
        send(self(), {:stats, payload["stats"]})
        {:ok, Map.put(payload, "id", Ecto.UUID.generate())}
      end)

      {:ok, _} = CharacterProvisioning.ensure_bot_character("companion", @tenant)
      assert_received {:stats, stats}
      stats
    end

    test "the live Neon Nexus theme, which never says 'cyberpunk' in its setting, gets cyberpunk stats" do
      neon_nexus = %{
        "setting" => "Neon Nexus City",
        "mechanic" => "netrunning, combat implants, corporate intrigue, choice and consequence",
        "tone" =>
          "high-tech low-life, paranoid transhumanism, corporate conspiracy, chrome dreams and silicon nightmares"
      }

      assert stats_made_under({:ok, neon_nexus}) == BotArmyRpg.Defaults.default_cyberpunk_stats()
    end

    test "a setting that says cyberpunk still gets cyberpunk stats" do
      assert stats_made_under({:ok, %{"setting" => "Cyberpunk"}}) ==
               BotArmyRpg.Defaults.default_cyberpunk_stats()
    end

    test "a fantasy theme gets pathfinder stats" do
      assert stats_made_under({:ok, %{"setting" => "fantasy", "mechanic" => "d20 + stat"}}) ==
               BotArmyRpg.Defaults.default_pathfinder_stats()
    end

    test "no theme, or one with null fields, gets pathfinder stats" do
      assert stats_made_under({:error, :not_found}) ==
               BotArmyRpg.Defaults.default_pathfinder_stats()

      assert stats_made_under({:ok, %{"setting" => nil, "mechanic" => nil}}) ==
               BotArmyRpg.Defaults.default_pathfinder_stats()
    end
  end

  describe "get_bot_character/2" do
    test "returns character when found" do
      tenant = "00000000-0000-0000-0000-000000000001"
      bot_id = "synapse"

      existing = %{
        "id" => Ecto.UUID.generate(),
        "bot_id" => bot_id,
        "tenant_id" => tenant,
        "name" => "The Seer"
      }

      BotArmyRpg.CharacterStoreMock
      |> expect(:get_by_bot_id, fn ^tenant, ^bot_id -> {:ok, existing} end)

      assert CharacterProvisioning.get_bot_character(bot_id, tenant) == existing
    end

    test "returns nil when not found" do
      tenant = "00000000-0000-0000-0000-000000000001"
      bot_id = "unknown_bot"

      BotArmyRpg.CharacterStoreMock
      |> expect(:get_by_bot_id, fn ^tenant, ^bot_id -> {:error, :not_found} end)

      assert CharacterProvisioning.get_bot_character(bot_id, tenant) == nil
    end
  end

  describe "bot_character_name/2" do
    test "uses theme persona name when available" do
      theme = BotArmyLibraryRuntime.Personality.ThemeConfig.fantasy()
      assert CharacterProvisioning.bot_character_name("gtd_bot", theme) == "The Lorekeeper"
    end

    test "falls back to sanitized bot_id" do
      assert CharacterProvisioning.bot_character_name("bot_army_job_applications", nil) ==
               "Job Applications"
    end
  end
end
