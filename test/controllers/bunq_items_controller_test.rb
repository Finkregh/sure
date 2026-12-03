require "test_helper"

# The setup wizard is what makes the connection usable: without it a family cannot turn
# imported bunq accounts into Sure accounts. These tests drive the real controller routes
# against the fixtures, so a broken link step fails here instead of in production.
class BunqItemsControllerTest < ActionDispatch::IntegrationTest
  setup do
    ensure_tailwind_build
    sign_in users(:family_admin)
    SyncJob.stubs(:perform_later)

    @family = families(:dylan_family)
    @bunq_item = bunq_items(:one)
    @bunq_account = bunq_accounts(:one)
  end

  test "create saves the connection and starts a sync" do
    SyncJob.expects(:perform_later).with { |sync| sync.syncable.is_a?(BunqItem) }.once

    assert_difference "BunqItem.count", 1 do
      post bunq_items_url, params: {
        bunq_item: { name: "bunq savings", api_key: "sandbox_key", api_base_url: "https://public-api.sandbox.bunq.com/v1" }
      }
    end

    item = BunqItem.order(:created_at).last
    assert_equal "sandbox_key", item.api_key
    # The form's Sandbox choice stores the endpoint, and the client then uses it.
    assert_equal Provider::Bunq::SANDBOX_BASE_URL, item.api_base_url
    assert_equal Provider::Bunq::SANDBOX_BASE_URL, Provider::Bunq.new(item).base_url
    assert_redirected_to settings_providers_path
  end

  test "create leaves the endpoint blank so production stays the default" do
    assert_difference "BunqItem.count", 1 do
      post bunq_items_url, params: { bunq_item: { name: "bunq current", api_key: "production_key", api_base_url: "" } }
    end

    item = BunqItem.order(:created_at).last
    assert_nil item.api_base_url
    assert_equal Provider::Bunq::PRODUCTION_BASE_URL, Provider::Bunq.new(item).base_url
  end

  test "the setup form offers the endpoint as a choice, production by default" do
    get connect_form_settings_providers_url(provider_key: "bunq")

    assert_response :success
    assert_select "select[name=?]", "bunq_item[api_base_url]" do
      assert_select "option[value='']", text: "Production", count: 1
      assert_select "option[value=?]", Provider::Bunq::SANDBOX_BASE_URL, text: "Sandbox", count: 1
      assert_select "option[value=''][selected]", count: 1
    end
  end

  # A row from before the endpoint became a choice can hold any URL. The form keeps it
  # as its own selected option, so saving the form cannot repoint the connection.
  test "the setup form keeps a stored custom endpoint as its own choice" do
    @bunq_item.update!(api_base_url: "https://bunq-proxy.example.com/v1")

    get connect_form_settings_providers_url(provider_key: "bunq")

    assert_response :success
    assert_select "select[name=?]", "bunq_item[api_base_url]" do
      assert_select "option[value=?][selected]", "https://bunq-proxy.example.com/v1", count: 1
    end
  end

  test "select_accounts lists the accounts that are not linked yet" do
    get select_accounts_bunq_items_url(accountable_type: "Depository")

    assert_response :success
    # The wizard must offer the imported account by name, in a dialog frame.
    assert_match "bunq Main", response.body
    assert_match "NL51BUNQ2093937468", response.body
  end

  test "select_accounts offers nothing once every account is linked" do
    @bunq_account.ensure_account_provider!(accounts(:depository))

    get select_accounts_bunq_items_url(accountable_type: "Depository")

    assert_response :success
    assert_match I18n.t("bunq_items.select_accounts.no_accounts_found"), response.body
  end

  # bunq keeps cancelled and not-yet-accepted monetary accounts in the same
  # list. Only an ACTIVE one can hold money, so the wizard must not offer them.
  test "select_accounts hides cancelled and pending accounts" do
    cancelled = create_bunq_account("Closed SEK", "SEK", "GB62TCCL04140473598399", "CANCELLED")
    pending = create_bunq_account("Joint invite", "EUR", "DE08370190001011138341", "PENDING_ACCEPTANCE")

    get select_accounts_bunq_items_url(accountable_type: "Depository")

    assert_response :success
    assert_match "bunq Main", response.body
    assert_no_match(/#{cancelled.name}/, response.body)
    assert_no_match(/#{pending.name}/, response.body)
  end

  test "link_accounts refuses an account that is not active" do
    cancelled = create_bunq_account("Closed SEK", "SEK", "GB62TCCL04140473598399", "CANCELLED")

    assert_no_difference [ "Account.count", "AccountProvider.count" ] do
      post link_accounts_bunq_items_url,
        params: { selected_account_ids: [ cancelled.id ], accountable_type: "Depository" }
    end

    # Nothing was created, so the wizard stays open and says so.
    assert_redirected_to select_accounts_bunq_items_path
    assert_equal I18n.t("bunq_items.link_accounts.link_failed"), flash[:alert]
  end

  test "link_accounts creates a Sure account and links the bunq account to it" do
    assert_difference [ "Account.count", "AccountProvider.count" ], 1 do
      post link_accounts_bunq_items_url,
        params: { selected_account_ids: [ @bunq_account.id ], accountable_type: "Depository" }
    end

    @bunq_account.reload
    assert @bunq_account.account.present?, "expected the bunq account to be linked"
    assert_equal "bunq Main", @bunq_account.account.name
    assert_equal "EUR", @bunq_account.account.currency
    assert_equal 1500.25, @bunq_account.account.balance
    assert_redirected_to accounts_path
  end

  test "link_accounts refuses to link the same account twice" do
    post link_accounts_bunq_items_url,
      params: { selected_account_ids: [ @bunq_account.id ], accountable_type: "Depository" }
    assert_redirected_to accounts_path

    assert_no_difference "AccountProvider.count" do
      post link_accounts_bunq_items_url,
        params: { selected_account_ids: [ @bunq_account.id ], accountable_type: "Depository" }
    end

    assert_redirected_to select_accounts_bunq_items_path
  end

  test "link_accounts reports a failure when nothing is selected" do
    assert_no_difference "AccountProvider.count" do
      post link_accounts_bunq_items_url, params: { selected_account_ids: [] }
    end

    assert_redirected_to select_accounts_bunq_items_path
  end

  test "link_existing_account attaches an existing Sure account to the bunq account" do
    account = accounts(:depository)

    post link_existing_account_bunq_items_url,
      params: { account_id: account.id, bunq_account_id: @bunq_account.id }

    assert_equal account, @bunq_account.reload.account
    assert_redirected_to account_path(account)
  end

  test "the setup dialog posts the account ids the controller reads" do
    get setup_accounts_bunq_item_url(@bunq_item)

    assert_response :success
    # The dialog submits a flat selected_accounts[] list; complete_account_setup must
    # read exactly that, or the wizard creates nothing.
    assert_select "input[name=?][value=?]", "selected_accounts[]", @bunq_account.id
  end

  test "select_existing_account renders the dialog for an existing Sure account" do
    account = accounts(:depository)

    get select_existing_account_bunq_items_url(account_id: account.id)

    assert_response :success
    assert_match "bunq Main", response.body
    assert_select "input[name=?][value=?]", "bunq_account_id", @bunq_account.id
  end

  test "setup_accounts finishes when every account is already linked" do
    @bunq_account.ensure_account_provider!(accounts(:depository))

    get setup_accounts_bunq_item_url(@bunq_item)

    assert_redirected_to accounts_path
  end

  test "complete_account_setup creates accounts from the ids the dialog posts" do
    assert_difference [ "Account.count", "AccountProvider.count" ], 1 do
      post complete_account_setup_bunq_item_url(@bunq_item),
        params: { selected_accounts: [ @bunq_account.id ] }
    end

    @bunq_account.reload
    assert @bunq_account.account.present?, "expected the dialog to link the account"
    assert_equal "bunq Main", @bunq_account.account.name
    assert_equal "checking", @bunq_account.account.accountable.subtype
    assert_redirected_to accounts_path
  end

  test "complete_account_setup inherits a savings subtype from the bunq account" do
    @bunq_account.update!(account_type: "savings")

    post complete_account_setup_bunq_item_url(@bunq_item),
      params: { selected_accounts: [ @bunq_account.id ] }

    assert_equal "savings", @bunq_account.reload.account.accountable.subtype
  end

  test "complete_account_setup still honours the per-account form shape" do
    assert_difference "Account.count", 1 do
      post complete_account_setup_bunq_item_url(@bunq_item),
        params: {
          accounts: {
            @bunq_account.id => { account_type: "depository", subtype: "savings", balance: "1500.25" }
          }
        }
    end

    assert_equal "savings", @bunq_account.reload.account.accountable.subtype
    assert_equal 1500.25, @bunq_account.account.balance
  end

  test "complete_account_setup skips a service the user marked as skip" do
    assert_no_difference "Account.count" do
      post complete_account_setup_bunq_item_url(@bunq_item),
        params: { accounts: { @bunq_account.id => { account_type: "skip" } } }
    end

    assert_redirected_to accounts_path
  end

  test "sync enqueues the connection's syncer" do
    SyncJob.expects(:perform_later).with { |sync| sync.syncable.is_a?(BunqItem) }.once

    post sync_bunq_item_url(@bunq_item)

    assert_response :redirect
  end

  test "preload_accounts starts a sync and opens the wizard" do
    SyncJob.expects(:perform_later).with { |sync| sync.syncable.is_a?(BunqItem) }.once

    get preload_accounts_bunq_items_url(accountable_type: "Depository")

    assert_redirected_to select_accounts_bunq_items_path(accountable_type: "Depository")
  end

  private

    def create_bunq_account(name, currency, account_number, account_status)
      @bunq_item.bunq_accounts.create!(
        bunq_account_id: SecureRandom.uuid,
        name: name,
        account_number: account_number,
        currency: currency,
        account_status: account_status,
        account_type: "checking",
        provider: "bunq"
      )
    end
end
