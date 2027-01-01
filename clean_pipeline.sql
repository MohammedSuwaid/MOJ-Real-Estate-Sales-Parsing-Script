.mode trash
-- creating lookup table 
CREATE OR REPLACE TABLE lookup_columns (
  col VARCHAR PRIMARY KEY,
  maps_to VARCHAR,
  KEEP BOOLEAN
);
INSERT INTO lookup_columns VALUES 
('المنطقة', 'Region', TRUE),
('المدينة', 'City', TRUE),
('المدينة / الحي', 'City_district', TRUE),
('الرقم المرجعي للصفقة', 'Deal_ref', TRUE),
('تاريخ الصفقة ميلادي', 'Date_greg', TRUE),
('تاريخ الصفقة هجري', 'Date_hijri', FALSE),
('تصنيف العقار', 'Classification', TRUE),
('عدد العقارات', 'Props_num', TRUE),
('السعر', 'Price', TRUE),
('المساحة', 'Area', TRUE),
('رقم مرجعي', 'Deal_ref', TRUE),
('الحي', 'City_district', TRUE),
('المخطط', 'Plan', FALSE),
('رقم القطعة', 'Plot_no', FALSE),
('التاريخ', 'Date_greg', TRUE),
('نوع العقار', 'Estate_type', FALSE),
('السعر بالريال السعودي', 'Price', TRUE),
('سعر المتر المربع', 'Price_m2', FALSE)
;
-- filename check
SELECT
CASE WHEN NOT regexp_full_match(parse_filename(file, true), 'MOJ-Sales-[0-9]{4}-Q[1-4]')
THEN error('File name not recognised: ' || parse_filename(file, true)) END AS name_check
FROM glob('data/MOJ-Sales-*.csv');
-- header check
SELECT 
CASE 
WHEN COUNT(column_name) > 0 THEN ERROR('Headers with no maps_to: ' || string_agg(column_name,', ')) 
END 
FROM (DESCRIBE SELECT * FROM read_csv('data/MOJ-Sales-*.csv', union_by_name=true, all_varchar=true)) AS r 
LEFT JOIN lookup_columns l on r.column_name = l.col WHERE l.col IS NULL;

-- loading stage fact with consistent columns
CREATE OR REPLACE TABLE staging_fact  AS
WITH wide AS 
(SELECT ROW_NUMBER() OVER() AS row_id, * FROM READ_CSV('data/MOJ-Sales-*.csv', union_by_name=true, all_varchar=true, filename=true)),

long AS (FROM wide UNPIVOT INCLUDE NULLS (val for header IN (COLUMNS(* EXCLUDE(ROW_ID, filename)))))

PIVOT (SELECT maps_to, row_id, parse_filename(filename, true) AS source_file, val FROM long L join lookup_columns LC ON L.header = LC.col WHERE KEEP = TRUE) ON maps_to using max(val);

-- parsing dates 
CREATE OR REPLACE TABLE receipt AS
WITH split_dates AS (
SELECT
row_id,
source_file,
regexp_extract(Date_greg, '[^0-9]') AS sep,
string_split(Date_greg,sep) AS parts
FROM staging_fact WHERE Date_greg IS NOT NULL
),
group_stats AS (
SELECT 
source_file,
sep,
bool_and(length(parts[1]) = 4) AS year1,
bool_and(length(parts[3]) = 4) AS year3,
MAX(TRY_CAST(parts[1] AS INT)) AS mx1,
MAX(TRY_CAST(parts[2] AS INT)) AS mx2,
MAX(TRY_CAST(parts[3] AS INT)) AS mx3
FROM split_dates
group by 1,2
)
SELECT 
source_file,
sep,
CASE WHEN year1 THEN 1 WHEN year3 THEN 3 ELSE NULL END AS y_pos,
CASE 
WHEN year1 AND mx2 > 12 AND mx3 <= 12 THEN 2
WHEN year1 AND mx3 > 12 AND mx2 <= 12 THEN 3
WHEN year3 AND mx1 > 12 AND mx2 <= 12 THEN 1
WHEN year3 AND mx2 > 12 AND mx1 <= 12 THEN 2
ELSE NULL END AS d_pos,
(6 - y_pos - d_pos) AS m_pos,
CASE 
WHEN y_pos IS NULL THEN 'STOP: no year found'
WHEN d_pos IS NULL THEN 'STOP: day and month cannot be told apart'
ELSE 'OK: the piece above 12 is the day'
END AS decided_by
FROM group_stats;

SELECT  
CASE 
WHEN COUNT(*) > 0 
THEN error('Problems with date parsing:' || chr(10) || string_agg('--> Source File: ' || source_file || ' | Separator: ' || '"' || sep || '"'|| ' | Problem: ' || decided_by,chr(10))) 
END AS problems
FROM receipt WHERE decided_by LIKE 'STOP%';

CREATE OR REPLACE TABLE clean_fact AS SELECT
S.* EXCLUDE (date_greg, sep, parts),
TRY(make_date(TRY_CAST(S.parts[R.y_pos] AS INT),TRY_CAST(S.parts[R.m_pos] AS INT),TRY_CAST(S.parts[R.d_pos] AS INT))) AS real_date,
FROM 
(SELECT *, regexp_extract(Date_greg, '[^0-9]') AS sep, string_split(Date_greg,sep) AS parts FROM staging_fact) AS S 
LEFT JOIN receipt AS R ON S.source_file = R.source_file AND S.sep = R.sep;

-- removed null rows
CREATE OR REPLACE TABLE removed_rows (row_id BIGINT, source_file VARCHAR, reason VARCHAR);

INSERT INTO removed_rows (row_id,source_file, reason) SELECT row_id, source_file, 'blank row' FROM staging_fact WHERE COLUMNS(* EXCLUDE(row_id,source_file)) IS NULL;
DELETE FROM clean_fact WHERE row_id IN (SELECT row_id FROM removed_rows);

-- remove missing or impossible dates
INSERT INTO removed_rows SELECT row_id, source_file, 'could not parse date' FROM clean_fact WHERE real_date IS NULL;
DELETE FROM clean_fact WHERE real_date IS NULL;

-- name/date check
INSERT INTO removed_rows SELECT row_id, source_file, 'date outside file quarter'
FROM clean_fact
WHERE string_split(source_file,'-')[3] != TRY_CAST(YEAR(real_date) AS TEXT) OR string_split(source_file,'-')[4] != 'Q' || TRY_CAST(QUARTER(real_date) AS TEXT);
DELETE FROM clean_fact WHERE row_id IN (SELECT row_id FROM removed_rows);

-- parsing Price, Area, Region, Props_num and Classification
CREATE OR REPLACE TABLE clean_fact AS 
WITH price_sep AS (
SELECT row_id, regexp_extract_all(Price, '[^0-9]') AS sep_list FROM clean_fact
)
SELECT 
cf.* EXCLUDE(Price, Area, Region, Props_num, Classification),
CASE 
WHEN NOT regexp_full_match(Price, '[0-9]+([.,][0-9]+)*') THEN NULL
WHEN length(list_distinct(sep_list[1:-2])) > 1 THEN NULL
WHEN sep_list = [] THEN TRY_CAST(Price AS DECIMAL(15,2))
WHEN length(sep_list) = 1 AND length(string_split(Price,regexp_extract(Price,'[^0-9]'))[-1]) = 3 THEN TRY_CAST(regexp_replace(Price,'[^0-9]','') AS DECIMAL(15,2))
WHEN length(sep_list) = 1 AND length(string_split(Price,regexp_extract(Price,'[^0-9]'))[-1]) != 3 THEN TRY_CAST(regexp_replace(Price, '[^0-9]', '.') AS DECIMAL(15,2))
WHEN length(sep_list) > 1 AND sep_list[1] = sep_list[-1] AND length(string_split(Price,sep_list[1])[-1]) = 3 THEN TRY_CAST(regexp_replace(Price,'[^0-9]','','g') AS DECIMAL(15,2))
WHEN length(sep_list) > 1 AND sep_list[1] = sep_list[-1] AND length(string_split(Price,sep_list[1])[-1]) != 3 THEN TRY_CAST(array_to_string(string_split_regex(Price,'[^0-9]')[1:-2], '') || '.' || string_split_regex(Price,'[^0-9]')[-1] AS DECIMAL(15,2))
WHEN length(sep_list) > 1 AND sep_list[1] != sep_list[-1] THEN TRY_CAST(array_to_string(string_split_regex(Price,'[^0-9]')[1:-2], '') || '.' || string_split_regex(Price,'[^0-9]')[-1] AS DECIMAL(15,2))
ELSE NULL
END AS Price,
CASE
WHEN regexp_full_match(Area, '([0-9]{1,3}(,[0-9]{3})+|[0-9]+)(\.[0-9]+)?') THEN TRY_CAST(replace(Area, ',', '') AS DECIMAL(15,2))
WHEN regexp_full_match(Area, '[0-9]+,[0-9]+') THEN TRY_CAST(replace(Area, ',', '.') AS DECIMAL(15,2))
ELSE NULL END AS Area,
r.canonical_ar AS Region,
CASE 
WHEN regexp_extract(cf.Props_num, '[^0-9]') = '' AND try_cast(cf.Props_num AS INT) > 0 THEN try_cast(cf.Props_num AS INT)
ELSE NULL
END AS Props_num,
trim(Classification) AS Classification
FROM clean_fact cf LEFT JOIN price_sep ps ON cf.row_id = ps.row_id LEFT JOIN read_csv('reference/region_mapping.csv',all_varchar=true) AS r on cf.Region = r.variant;

INSERT INTO removed_rows
SELECT * FROM (
SELECT row_id, source_file,
CASE 
WHEN Price IS NULL THEN 'could not parse price'
WHEN Area IS NULL THEN 'could not parse area'
WHEN Area <= 0 OR Price <= 0 THEN 'Impossible Area or Price'
WHEN Region IS NULL THEN 'Region mapping issues'
WHEN Props_num IS NULL THEN 'unknown Props_num'
WHEN Classification NOT IN ('سكني','تجاري','زراعي','صناعي','سكني تجاري','أخرى') OR Classification IS NULL THEN 'unknown classification'
END AS reason
FROM clean_fact
)
WHERE reason IS NOT NULL;

DELETE FROM clean_fact WHERE row_id IN (SELECT row_id FROM removed_rows);

-- parsing city

-- flat copy for comparing spellings, never saved
CREATE OR REPLACE MACRO flatten(x) AS regexp_replace(regexp_replace(x,'(^| |/)(ال)?[أإآ]','\1\2ا','g'),'ه( |/|$)','ة\1','g');

CREATE OR REPLACE TABLE clean_fact AS
WITH flat_cities AS (
SELECT DISTINCT
Region,
City,
flatten(City) AS flat_city
FROM clean_fact
),
city_reciept AS (
SELECT
fc.Region,
fc.City,
coalesce(oc.official_name, cm.canonical_ar, fc.City) AS final_city,
CASE
WHEN oc.official_name = fc.City THEN 'already correct'
WHEN oc.official_name IS NOT NULL THEN 'fuzzy'
WHEN cm.canonical_ar IS NOT NULL THEN 'mapping file'
ELSE 'not recognised'
END AS fixed_by
FROM flat_cities fc LEFT JOIN read_csv('reference/official_cities.csv') AS oc ON fc.Region = oc.Region
AND levenshtein(fc.flat_city, flatten(oc.official_name)) BETWEEN 0 AND 1
LEFT JOIN read_csv('reference/city_mapping.csv') AS cm ON fc.City = cm.variant
QUALIFY row_number() OVER (PARTITION BY fc.Region,fc.City ORDER BY levenshtein(fc.flat_city,flatten(oc.official_name))) = 1
)
SELECT
cf.* EXCLUDE (City),
cr.final_city AS City,
coalesce(cr.fixed_by, 'not recognised') AS fixed_by
FROM clean_fact cf LEFT JOIN city_reciept cr ON cf.Region = cr.Region AND cf.City = cr.City;

INSERT INTO removed_rows SELECT
row_id,
source_file,
'unrecognized cities'
FROM clean_fact WHERE fixed_by = 'not recognised';

DELETE FROM clean_fact WHERE fixed_by = 'not recognised';
ALTER TABLE clean_fact DROP COLUMN fixed_by;

-- parsing city_district 
UPDATE clean_fact SET City_district = City_district
  .regexp_replace('^[^/]*/', City || '/')
  .string_split('/')
  .list_transform(lambda x: trim(x))
  .array_to_string('/')
  .regexp_replace('\s+', ' ', 'g');

CREATE OR REPLACE TABLE clean_fact AS
WITH counted AS (
SELECT 
City_district, 
flatten(City_district) AS flat_district, 
count(*) AS deals
FROM clean_fact group by 1,2
),
winners AS (
SELECT 
flat_district, 
argmax(City_district,(deals,City_district)) AS CD 
FROM counted group by 1
)
SELECT 
cf.* EXCLUDE(City_district),  
w.CD AS City_district
FROM clean_fact AS cf LEFT JOIN winners AS w ON flatten(City_district) = w.flat_district;

INSERT INTO removed_rows SELECT 
row_id, source_file,'unknown city district' 
FROM clean_fact WHERE City_district IS NULL OR City_district NOT LIKE '%_/_%';

DELETE FROM clean_fact WHERE City_district IS NULL OR City_district NOT LIKE '%_/_%';

-- parsing deal_ref

-- remove null deal_refs 
INSERT INTO removed_rows SELECT row_id, source_file, 'null deal_ref' FROM clean_fact WHERE Deal_ref IS NULL;
DELETE FROM clean_fact WHERE Deal_ref IS NULL;

-- remove duplicate rows
CREATE OR REPLACE TABLE clean_fact AS
SELECT 
cf.*, 
LAG(row_id) OVER(PARTITION BY cf.Classification, cf.Deal_ref, cf.real_date, cf.Price, cf.Area, cf.Region, cf.City, cf.City_district, cf.Props_num ORDER BY row_id) AS prev_row 
FROM clean_fact AS cf;

INSERT INTO removed_rows SELECT row_id, source_file, 'duplicate row' FROM clean_fact WHERE prev_row IS NOT NULL;
DELETE FROM clean_fact WHERE prev_row IS NOT NULL;
ALTER TABLE clean_fact DROP prev_row;

-- remove duplicate deal_refs with varying dates
CREATE OR REPLACE TABLE clean_fact AS
SELECT cf.* NOT LIKE 'RANK', RANK() OVER(PARTITION BY Deal_ref ORDER BY real_date DESC) AS RANK FROM clean_fact AS cf;

INSERT INTO removed_rows SELECT row_id, source_file, 'duplicate deal_ref with varying dates' FROM clean_fact WHERE RANK > 1;
DELETE FROM clean_fact WHERE RANK > 1;
ALTER TABLE clean_fact DROP COLUMN RANK;

-- remove duplicate deal_refs with equal dates
CREATE OR REPLACE TABLE clean_fact AS 
WITH A AS (
SELECT Deal_ref, 'Remove' AS flag FROM clean_fact group by 1 having count(*) > 1
)
SELECT cf.* NOT LIKE 'flag', A.flag FROM clean_fact AS cf LEFT JOIN A ON cf.Deal_ref = A.Deal_ref;

INSERT INTO removed_rows SELECT row_id, source_file, 'duplicate deal_ref' FROM clean_fact WHERE flag IS NOT NULL;
DELETE FROM clean_fact WHERE flag IS NOT NULL;
ALTER TABLE clean_fact DROP COLUMN flag;

-- Final checks
SELECT 
CASE 
WHEN (SELECT count(*) FROM read_csv('data/MOJ-Sales-*.csv', union_by_name=true,all_varchar=true)) != (SELECT count(*) FROM clean_fact) + (SELECT count(*) FROM removed_rows) THEN error('missing rows')
WHEN (SELECT count(*) FROM clean_fact GROUP BY Deal_ref HAVING COUNT(*) > 1 LIMIT 1) > 0 THEN error('duplicate deal_refs')
WHEN (SELECT COUNT(*) FROM clean_fact WHERE COLUMNS(*) IS NOT NULL) != (SELECT COUNT(*) FROM clean_fact) THEN error('some columns have empty values on some rows')
END;


-- removed rows file and full data file
INSTALL EXCEL;
LOAD EXCEL;
COPY(SELECT sf.*, rr.reason FROM staging_fact sf JOIN removed_rows rr ON sf.row_id = rr.row_id) TO 'squeaky_clean/removed_rows.xlsx' (FORMAT xlsx, HEADER TRUE);
COPY(SELECT * EXCLUDE (row_id) FROM clean_fact) TO 'squeaky_clean/All_Sales.csv' (FORMAT CSV, HEADER TRUE, FORCE_QUOTE (City_district));

-- Produce xlsx files 
COPY (
SELECT 
'COPY(SELECT * EXCLUDE(row_id) FROM clean_fact WHERE YEAR(real_date) = ' || year || ') TO "squeaky_clean/MOJ-Sales-' || year || '.xlsx" (FORMAT XLSX, HEADER true);'
FROM (SELECT DISTINCT YEAR(real_date) AS year FROM clean_fact)
) TO 'yearly_files.sql' (FORMAT csv, HEADER false, QUOTE '');

.read yearly_files.sql
.mode duckbox
-- how many deals were removed, and why
SELECT reason, count(*) AS deals FROM removed_rows GROUP BY reason ORDER BY deals DESC;
