set(CMAKE_OBJCXX_STANDARD 20)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_EXTENSIONS OFF)
find_library(APPKIT_FRAMEWORK AppKit REQUIRED)

add_library(moneta_desktop_ui STATIC Controls.mm BookWindow.mm ExpenseBrowser.mm Forms.mm)
target_compile_options(moneta_desktop_ui PRIVATE -fobjc-arc -Wall -Wextra)
target_include_directories(moneta_desktop_ui PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(moneta_desktop_ui PUBLIC moneta_interface "${APPKIT_FRAMEWORK}")

add_executable(moneta_desktop MACOSX_BUNDLE App.mm Moneta.icns)
target_compile_options(moneta_desktop PRIVATE -fobjc-arc -Wall -Wextra)
target_link_libraries(moneta_desktop PRIVATE moneta_desktop_ui)
set_source_files_properties(Moneta.icns PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
set_target_properties(moneta_desktop PROPERTIES
    OUTPUT_NAME Moneta
    RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}"
    MACOSX_BUNDLE_BUNDLE_NAME Moneta
    MACOSX_BUNDLE_GUI_IDENTIFIER "org.moneta.desktop"
    MACOSX_BUNDLE_ICON_FILE Moneta.icns
    MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
    MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
)

if(BUILD_TESTING)
    add_executable(desktop_workflow_tests "${PROJECT_SOURCE_DIR}/tests/desktop_workflow.mm")
    target_compile_options(desktop_workflow_tests PRIVATE -fobjc-arc -Wall -Wextra)
    target_link_libraries(desktop_workflow_tests PRIVATE moneta_desktop_ui)
    add_test(NAME desktop_workflow COMMAND desktop_workflow_tests $<TARGET_FILE:moneta_cli>)
    set_tests_properties(desktop_workflow PROPERTIES TIMEOUT 60)
endif()
