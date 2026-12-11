# shellcheck shell=bash
# Check 2: the sandbox holds exactly one account, it is the test account, and it is active.
check_account_is_test() {
    sandbox_call GET "admin/accounts"
    [ "$HTTP_STATUS" = 200 ] || { problem "admin/accounts answered $HTTP_STATUS $(reply_error)"; return 1; }
    [ "$(json_field '.accounts | length')" = 1 ] ||
        { problem "the sandbox must hold exactly one account (add \"Test\" on /dashboard/brain-sandbox)"; return 1; }
    [ "$(json_field '.accounts[0].test')" = true ] || { problem "the sandbox's account is not marked test"; return 1; }
    [ "$(json_field '.accounts[0].state')" = active ] || { problem "the test account is not active"; return 1; }
    local id
    id="$(json_field '.accounts[0].id')"
    [[ "$id" =~ $ACCOUNT_ID_SHAPE ]] || { problem "the account id has an unexpected shape"; return 1; }
    ACCOUNT_ID="$id"
}
