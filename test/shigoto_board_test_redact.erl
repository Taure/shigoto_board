-module(shigoto_board_test_redact).
-export([args_only/1, crash/1, not_a_job/1]).

args_only(Job) ->
    Job#{meta => ~"{}", errors => []}.

crash(_Job) ->
    error(redaction_bug).

not_a_job(_Job) ->
    undefined.
