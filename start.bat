@echo off
if not exist squeaky_clean mkdir squeaky_clean
echo parsing data. please wait for a few seconds.
duckdb -f clean_pipeline.sql
if errorlevel 1 (
    echo OPERATION FAILED. The reason is written above.
    echo Do not use the files in squeaky_clean.
) else (
    echo success! 
    echo Clean files can be found in "squeaky_clean" folder
)
pause