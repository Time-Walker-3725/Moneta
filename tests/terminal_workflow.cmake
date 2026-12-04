# Drive the same prompts and SQLite file as a person, then reopen the book.
string(RANDOM LENGTH 12 suffix)
set(dir "${CMAKE_CURRENT_BINARY_DIR}/terminal-test-${suffix}")
file(MAKE_DIRECTORY "${dir}")
string(TIMESTAMP year "%Y")
math(EXPR future "${year} + 3")
set(first "${future}-01-31")

function(session input)
    file(WRITE "${dir}/input" "${input}")
    execute_process(COMMAND "${PROGRAM}" "${dir}/book.sqlite" INPUT_FILE "${dir}/input"
        OUTPUT_VARIABLE output ERROR_VARIABLE error RESULT_VARIABLE status TIMEOUT 30)
    if(NOT status EQUAL 0 OR error OR output MATCHES "Not applied:|Unknown command|Due payments not applied")
        message(FATAL_ERROR "Terminal session failed: ${error}\n${output}")
    endif()
    foreach(expected IN LISTS ARGN)
        string(FIND "${output}" "${expected}" found)
        if(found LESS 0)
            message(FATAL_ERROR "Missing '${expected}' in:\n${output}")
        endif()
    endforeach()
endfunction()

string(CONCAT setup
    "new\nBank\ncash\nINR\n2\n100\n\n"
    "new\nWallet\ncash\nINR\n2\n0\n"
    "new\nLoan\npayable\nINR\n2\n0\n"
    "record\nincome\n1\n23.45\nSalary\n\n"
    "record\nsubscription\n1\n3.45\nMusic\n\n"
    "receipt\n3\n2\nAudio\n2\nVideo\n1.45\n\n"
    "record\ndebt\n3\n1\n10\nBorrow\n\n"
    "schedule\ntransfer\n1\n2\n20\nTop up wallet\n${first}\nweekly\n"
    "schedule\ninvest\n1\n25\n525\nDeposit\n${first}\nmonthly\n"
    "due\nall\n${first}\naccounts\nquit\n")
session("${setup}" "Posted 2 scheduled payment(s)." "Bank (cash): 85.00 INR" "Wallet (cash): 20.00 INR"
    "Loan (payable): -10.00 INR")
string(CONCAT reopen "due\nall\n${first}\nschedules\njournal\nreceipt\n3\n\ninvestments\n"
    "cancel\n1\nschedules\nundo\nschedules\nredo\nnew\nunfinished account\n:back\naccounts\nquit\n")
session("${reopen}" "Posted 0 scheduled payment(s)." "weekly | next ${future}-02-07" "weekly | stopped"
    "subscription | Bank -3.45 INR | Music" "Video | 1.45 INR" "Deposit | 25.00 INR | 525 bp"
    "Cancelled." "Bank (cash): 85.00 INR")
file(REMOVE_RECURSE "${dir}")
