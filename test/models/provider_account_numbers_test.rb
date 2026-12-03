require "test_helper"

class ProviderAccountNumbersTest < ActiveSupport::TestCase
  setup do
    @family = families(:empty)
    @other_family = families(:dylan_family)
  end

  test "reads the number a provider account carries" do
    create_fio_account(@family, name: "Sparkonto", iban: "NL58BUNQ2070945626")

    assert_includes ProviderAccountNumbers.numbers(@family), "NL58BUNQ2070945626"
  end

  test "does not read another family's provider accounts" do
    create_fio_account(@other_family, name: "Theirs", iban: "DE08370190001011138341")

    assert_empty ProviderAccountNumbers.numbers(@family)
  end

  test "resolves the Sure account a provider account is linked to" do
    account = @family.accounts.create!(name: "Sparkonto", currency: "EUR", balance: 0, accountable: Depository.new)
    fio_account = create_fio_account(@family, name: "Sparkonto", iban: "NL58BUNQ2070945626")
    fio_account.ensure_account_provider!(account)

    # Compared without the spacing or case the number is shown with.
    assert_equal [ account.id ], ProviderAccountNumbers.account_ids_for(@family, "nl58 bunq 2070 9456 26")
  end

  test "lists a provider account that carries no number without one" do
    create_fio_account(@family, name: "Ohne IBAN", iban: nil)

    assert_empty ProviderAccountNumbers.entries(@family)
  end

  test "names the provider each number came from" do
    create_fio_account(@family, name: "Sparkonto", iban: "NL58BUNQ2070945626")

    entry = ProviderAccountNumbers.entries(@family).first

    assert_equal "fio", entry.provider_key
    assert_equal "FioAccount", entry.provider_account_type
  end

  # The point of reading every declared connection is that a provider cannot be
  # forgotten: this asserts the class covers every connection whose
  # provider-account table keeps a number at all.
  test "reads every declared connection that keeps an account number" do
    expected = Provider::Factory.connection_declarations.filter_map do |declaration|
      model = declaration[:type].constantize.reflect_on_association(declaration[:accounts])&.klass
      next if model.nil?
      next unless (ProviderAccountNumbers::COLUMNS & model.column_names).any?

      [ declaration[:key], model, (ProviderAccountNumbers::COLUMNS & model.column_names).first ]
    end

    assert_equal expected.map(&:first).sort, ProviderAccountNumbers.sources.map(&:first).sort
    assert_includes ProviderAccountNumbers.sources.map(&:first),
                    "fio", "a provider that keeps a number is read"
  end

  test "normalizes a number for comparison" do
    assert_equal "NL58BUNQ2070945626", ProviderAccountNumbers.normalize("NL58 BUNQ 2070 9456 26")
    assert_nil ProviderAccountNumbers.normalize("  ")
  end

  private
    def create_fio_account(family, name:, iban:)
      item = family.fio_items.create!(name: "fio", token: "test_token")
      item.fio_accounts.create!(fio_account_id: SecureRandom.hex(4), name: name, currency: "EUR", iban: iban)
    end
end
