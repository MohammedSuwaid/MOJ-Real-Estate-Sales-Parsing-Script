# MOJ Sales Parsing Script

A data cleaning script for the real estate sales files of the Saudi Ministry of Justice (MOJ). It's made for business users who want little to no interaction with a database: double-click `start.bat` and get clean Excel files.

Tested on all 27 quarterly files from 2020-Q1 to 2026-Q3. Of 1,504,731 rows, 1,504,717 came out clean and 14 were removed, each with a reason.

## Before you start

- You need 64-bit Windows, and internet for the first run.
- Click the green **Code** button at the top of this page, then **Download ZIP**, and extract it. The MOJ sales files from 2020-Q1 to 2026-Q3 are already in its `data` folder.
- To add a newer quarter, download it from [civillizard's repository](https://github.com/civillizard/Saudi-Real-Estate-Data/tree/HEAD/moj/sales) and put it in `data` too. Compressed files (`.csv.gz`) work as they are.
- Files from anywhere else must be named like `MOJ-Sales-2025-Q2.csv`.

Your folder should look like this:

```
your folder
├── start.bat                  the only thing you need to double-click
├── clean_pipeline.sql         the script
├── duckdb.exe                 the program that runs the script
├── README.md                  how to use it
├── LICENSE                    license of this script
├── THIRD_PARTY_LICENSES.txt   licenses of the included files
├── data                       the MOJ sales files (unclean)
└── reference                  mapping and lookup files used for cleaning
```

## How to use it

Double-click `start.bat` and wait about a minute. If Windows warns you about it, click **More info**, then **Run anyway**.

When it's done, it shows a success message and how many rows were removed for which reason. The results are in a new folder called `squeaky_clean`:

| File | What it contains |
|---|---|
| `MOJ-Sales-20XX.xlsx` | One file per year, so you can analyze the data in Excel despite its limit of about 1 million rows. |
| `All_Sales.csv` | All rows in one file, for tools other than Excel. |
| `removed_rows.xlsx` | All rows that were wrong or impossible to parse, with their original values and the reason. |

**If it fails,** the reason is shown in red. Don't use the files in `squeaky_clean` until it says success.

## What it fixes

**Inconsistent file structure.** Some files have different column names, or more or fewer columns. The script keeps the most important columns, the ones that all files have, and gives them the same name everywhere:

- `الرقم المرجعي للصفقة` and `رقم مرجعي` both become `Deal_ref`
- `المدينة / الحي` and `الحي` both become `City_district`
- `المخطط` only appears in some files, so it's dropped

**Then it cleans every column:**

| Column | What the script does |
|---|---|
| `real_date` | Dates come in different formats, so the script works out from the values which part is the day, the month and the year. A number above 12 can't be a month, for example. If it can't be sure, it stops instead of guessing. Deals dated outside the year and quarter of their file are removed. |
| `Price` | Some files write `190,000`, others `32000` or `2500000.0`. The script works out which separator means thousands and which means decimals, and turns every price into a normal number. |
| `Area` | Same problem as the price, solved in a similar way. Impossible values, like an area of 0, are removed. |
| `Region` | A mapping file gives every region one spelling, so its data isn't split across several names. `منطقة مكة المكرمه` and `منطقة مكة المكرمة` both become `منطقة مكة المكرمة`. |
| `City` | City names are compared with a list of correct names, and fuzzy matching allows one wrong letter. A second list covers known misspellings that are further off. `جده` becomes `جدة`. |
| `City_district` | Always written as city/district, with `/` as the only separator. Some files write `حي` instead of the city. When a district has several spellings in the same city, like `الرحبه` and `الرحبة`, the most common one is used. |
| `Props_num` | The number of properties in the deal. It must be a whole number above 0, otherwise the row is removed. |
| `Classification` | Must be one of the expected types, like residential or commercial, otherwise the row is removed. |
| `Deal_ref` | Must be unique. If the whole row is a duplicate, one copy is kept. If only the reference is the same, the latest date is kept. If the dates are the same too, all of them are removed, because there's no way to tell which one is right. |

`source_file` shows which MOJ file each deal came from.

At the end, the script checks itself: clean rows plus removed rows must equal the rows in your files, no reference may appear twice, and no value may be missing. Otherwise it stops before it writes any results.

## Good to know

- **Riyadh city almost disappears from the 2026 files,** because its sales moved to the Real Estate Registry. The files have 19,642 Riyadh city deals in 2024-Q4, but only 1 in 2026-Q3.
- **Unusual prices and areas are kept on purpose.** Only impossible ones are removed. Whether the rest belongs in your analysis is your decision.
- **Use the `.xlsx` files in Excel.** `All_Sales.csv` shows Arabic as gibberish there.
- **Close the result files in Excel** before you run it again.
- **If you use fewer years than last time,** delete `squeaky_clean` first. Old yearly files stay there otherwise.

## Credits

- Data: Saudi Ministry of Justice, published on the [Open Data Platform](https://open.data.gov.sa)
- Collected files and region mapping: Mamdoh AlOqiel, [Saudi-Real-Estate-Data](https://github.com/civillizard/Saudi-Real-Estate-Data)
- [DuckDB](https://duckdb.org), which runs the script

This project isn't connected to the Ministry of Justice.
