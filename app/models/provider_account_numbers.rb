# frozen_string_literal: true

# The account numbers a family holds at its connected providers.
#
# A bank reports a move between two of the family's own accounts as an ordinary
# payment whose counterparty is the family itself: same name, opposite amount,
# no "transfer" anywhere in the text. Recognising that needs the numbers the
# family's connections know — an account that exists at the bank but was never
# added to Sure still holds the family's money.
#
# No importer or provider should have to know which connections exist to ask
# that. Every declared connection names its item class and the provider-account
# association it owns, and a provider keeps the number in `iban` or
# `account_number`, so this reads all of them.
#
# Reading happens in Ruby rather than SQL on purpose: the columns differ in
# collation, storage and (for some providers) encryption, and a family has a
# handful of provider accounts, not thousands.
class ProviderAccountNumbers
  # The columns a provider-account table may keep the number in. Which of them a
  # table has is a provider detail, so it is read from the table.
  COLUMNS = %w[iban account_number].freeze

  # One provider account that carries a number, and the Sure account it is linked
  # to, if any.
  Entry = Data.define(:provider_key, :provider_account_type, :provider_account_id, :number, :account_id) do
    # IBANs are shown grouped and in either case; anything but letters and digits
    # is decoration. Short account numbers survive this unchanged.
    def normalized
      ProviderAccountNumbers.normalize(number)
    end
  end

  class << self
    # Every provider account of this family that carries a number.
    # @return [Array<Entry>]
    def entries(family)
      sources.flat_map { |provider_key, model, column| entries_for(family, provider_key, model, column) }
    end

    # The numbers, as the providers store them. Normalise before comparing.
    # @return [Set<String>]
    def numbers(family)
      entries(family).filter_map { |entry| entry.number.presence }.to_set
    end

    # The Sure accounts the family linked to a provider account with this number.
    # This is how an import asks "is this counterparty one of ours?".
    # @return [Array<String>] account ids
    def account_ids_for(family, number)
      wanted = normalize(number)
      return [] if wanted.blank?

      entries(family)
        .select { |entry| entry.account_id.present? && entry.normalized == wanted }
        .map(&:account_id)
        .uniq
    end

    # @return [String, nil] the number with its decoration removed, for comparison
    def normalize(number)
      number.to_s.gsub(/[^0-9A-Za-z]/, "").upcase.presence
    end

    # The provider-account models this reads, one per declared connection that
    # keeps a number. Public because "every provider is covered" is worth
    # asserting: a provider added without being read here is invisible to every
    # caller of this class.
    # @return [Array<Array(String, Class, String)>] provider key, model, column
    def sources
      Provider::Factory.connection_declarations.filter_map do |declaration|
        model = declaration[:type].constantize.reflect_on_association(declaration[:accounts])&.klass
        next if model.nil?

        column = COLUMNS.find { |candidate| model.column_names.include?(candidate) }
        next if column.nil?

        [ declaration[:key], model, column ]
      end
    end

    private

      def entries_for(family, provider_key, model, column)
        item_association = model.reflect_on_all_associations(:belongs_to)
                                .find { |association| association.name.to_s.end_with?("_item") }
        return [] if item_association.nil?

        # Scoped through the item, because that is where the family lives for
        # every provider; the provider account itself does not know it.
        rows = model
          .joins(item_association.name)
          .where(item_association.klass.table_name => { family_id: family.id })
          .where.not(column => [ nil, "" ])
          .pluck(:id, column)

        return [] if rows.empty?

        account_ids = AccountProvider
          .where(provider_type: model.polymorphic_name, provider_id: rows.map(&:first))
          .pluck(:provider_id, :account_id)
          .to_h

        rows.map do |provider_account_id, number|
          Entry.new(
            provider_key: provider_key,
            provider_account_type: model.polymorphic_name,
            provider_account_id: provider_account_id,
            number: number,
            account_id: account_ids[provider_account_id]
          )
        end
      end
  end
end
