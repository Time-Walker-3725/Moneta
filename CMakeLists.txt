cmake_minimum_required(VERSION 3.20)
project(Moneta VERSION 0.1.0 LANGUAGES CXX)

find_package(SQLite3 3.33 REQUIRED)
if(NOT TARGET SQLite3::SQLite3)
    add_library(SQLite3::SQLite3 ALIAS SQLite::SQLite3)
endif()

add_library(moneta
    src/core/money.cpp
    src/accounting/book.cpp
    src/storage/book_database.cpp
    src/storage/book_records.cpp
    src/storage/book_store.cpp
    src/expenses/expense_tree.cpp
    src/expenses/expense_queries.cpp
    src/expenses/tag_registry.cpp
    src/expenses/expense_history.cpp
    src/storage/expense_store.cpp
)
target_link_libraries(moneta PRIVATE SQLite3::SQLite3)
target_include_directories(moneta PUBLIC include)
target_compile_features(moneta PUBLIC cxx_std_20)
set_target_properties(moneta PROPERTIES CXX_EXTENSIONS OFF)

if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(moneta PRIVATE -Wall -Wextra -Wpedantic)
endif()

add_library(moneta_interface STATIC src/interface/book_actions.cpp)
target_include_directories(moneta_interface PUBLIC src/interface)
target_link_libraries(moneta_interface PUBLIC moneta)

add_executable(moneta_cli src/cli/main.cpp)
target_link_libraries(moneta_cli PRIVATE moneta_interface)
set_target_properties(moneta_cli PROPERTIES OUTPUT_NAME moneta)

include(CTest)
if(APPLE)
    option(MONETA_BUILD_DESKTOP "Build the native macOS desktop app" ON)
    if(MONETA_BUILD_DESKTOP)
        enable_language(OBJCXX)
        add_subdirectory(src/desktop)
    endif()
endif()
if(BUILD_TESTING)
    add_test(NAME terminal_workflow COMMAND ${CMAKE_COMMAND}
        "-DPROGRAM=$<TARGET_FILE:moneta_cli>" -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/terminal_workflow.cmake")
    add_executable(book_database_tests tests/unit/book_database_tests.cpp)
    target_link_libraries(book_database_tests PRIVATE moneta SQLite3::SQLite3)
    add_test(NAME book_database_tests COMMAND book_database_tests)
    add_executable(book_tests tests/unit/book_tests.cpp)
    target_link_libraries(book_tests PRIVATE moneta)
    add_test(NAME book_tests COMMAND book_tests)
    add_executable(expense_tree_tests tests/unit/expense_tree_tests.cpp)
    target_link_libraries(expense_tree_tests PRIVATE moneta)
    add_test(NAME expense_tree_tests COMMAND expense_tree_tests)
    add_executable(tag_registry_tests tests/unit/tag_registry_tests.cpp)
    target_link_libraries(tag_registry_tests PRIVATE moneta)
    add_test(NAME tag_registry_tests COMMAND tag_registry_tests)
    add_executable(expense_store_tests tests/unit/expense_store_tests.cpp)
    target_link_libraries(expense_store_tests PRIVATE moneta)
    add_test(NAME expense_store_tests COMMAND expense_store_tests)
endif()

option(MONETA_BUILD_BENCHMARKS "Build the optional expense-tree benchmark" OFF)
if(MONETA_BUILD_BENCHMARKS)
    add_executable(expense_tree_benchmark benchmarks/expense_tree_benchmark.cpp)
    target_link_libraries(expense_tree_benchmark PRIVATE moneta)
endif()
