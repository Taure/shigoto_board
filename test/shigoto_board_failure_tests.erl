-module(shigoto_board_failure_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_failure).

read_test_() ->
    [
        ?_assertEqual({ok, [1]}, ?M:read({ok, [1]})),
        ?_assertEqual({failed, {tag, timeout}}, ?M:read({error, timeout})),
        ?_assertEqual(
            {failed, {sqlstate, ~"57014"}},
            ?M:read({error, {pgsql_error, #{code => ~"57014", message => ~"quotes a row"}}})
        ),
        ?_assertEqual({failed, unknown}, ?M:read(ok)),
        ?_assertEqual({failed, unknown}, ?M:read({ok, 1, 2})),
        ?_assertEqual({failed, unknown}, ?M:read([]))
    ].
