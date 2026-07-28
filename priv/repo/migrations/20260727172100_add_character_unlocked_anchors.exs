defmodule Grimmorts.Repo.Migrations.AddCharacterUnlockedAnchors do
  use Ecto.Migration

  def change do
    alter table(:characters) do
      add :unlocked_anchors, {:array, :string},
        null: false,
        default: ["lanternwatch"]
    end

    create constraint(:characters, :characters_unlocked_anchors_not_empty,
             check: "cardinality(unlocked_anchors) > 0"
           )
  end
end
