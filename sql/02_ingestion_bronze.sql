/* ============================================================
   PROJET : MutuelleProtect – Pipeline AssurSanté 360
   FICHIER : 02_ingestion_bronze.sql
   OBJECTIF :
   - Définir les FILE FORMATS
   - Créer les tables BRONZE (RAW)
   - Charger les données depuis AWS S3
   ============================================================ */

USE ROLE SYSADMIN;
USE DATABASE MUTUELLE_PROTECT;
USE SCHEMA BRONZE;

---------------------------------------------------------------
-- 1. FILE FORMATS
---------------------------------------------------------------

-- Format CSV pour flux_liq_soins
CREATE OR REPLACE FILE FORMAT FF_CSV_LEGACY
  TYPE = 'CSV'
  FIELD_DELIMITER = ';'
  SKIP_HEADER = 1
  ENCODING = 'ISO-8859-1'
  DATE_FORMAT = 'DD/MM/YYYY'
  NULL_IF = ('', 'NULL', 'N/A')
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'
  ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE
  COMMENT = 'Format CSV mainframe - encodage latin1';

-- Format NDJSON pour logs app mobile (chargement en TEXT brut)
CREATE OR REPLACE FILE FORMAT FF_JSON_NDJSON
  TYPE = 'CSV'              -- CSV pour lire ligne par ligne !
  FIELD_DELIMITER = 'NONE'  -- Pas de délimiteur
  RECORD_DELIMITER = '\n'   -- Une ligne = un enregistrement
  SKIP_HEADER = 0
  FIELD_OPTIONALLY_ENCLOSED_BY = 'NONE'
  TRIM_SPACE = FALSE
  ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE
  COMMENT = 'NDJSON chargé en texte brut ligne par ligne';

-- Format AVRO pour référentiel contrats
CREATE OR REPLACE FILE FORMAT FF_AVRO
  TYPE = 'AVRO'
  COMMENT = 'Format AVRO pour master data contrats';


---------------------------------------------------------------
-- 2. TABLES BRONZE (RAW)
---------------------------------------------------------------
  
  -- Table RAW pour les prestations santé (CSV Legacy)
CREATE OR REPLACE TABLE RAW_SOINS (
  id_prestation STRING,
  nir_adherent_hash STRING,  
  date_acte STRING,           
  code_acte STRING,
  montant_depense FLOAT,
  base_remb_securite_sociale FLOAT,
  montant_vers_ro FLOAT,
  montant_vers_rc FLOAT,
  type_praticien STRING,
  _loaded_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);


-- Table RAW pour les logs app mobile (JSON)
CREATE OR REPLACE TABLE RAW_LOGS (
   raw_json_text STRING,  -- STRING au lieu de VARIANT
  _loaded_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Table RAW pour les contrats famille (AVRO)
CREATE OR REPLACE TABLE RAW_CONTRATS (
  raw_avro VARIANT,
  _loaded_at   TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);
---------------------------------------------------------------
-- 3. INGESTION CSV – SOINS
---------------------------------------------------------------
-- ÉTAPE 1 : Créer une table STAGING temporaire 
CREATE OR REPLACE TEMPORARY TABLE RAW_SOINS_STAGING (
  id_prestation STRING,
  nir_adherent STRING,              
  date_acte STRING,
  code_acte STRING,
  montant_depense STRING,
  base_remb_securite_sociale STRING,
  montant_vers_ro STRING,
  montant_vers_rc STRING,
  type_praticien STRING
);

-- ÉTAPE 2 : Charger les données brutes dans STAGING
COPY INTO RAW_SOINS_STAGING
FROM @s3_mutuelle_stage/soins/
FILE_FORMAT = (FORMAT_NAME = 'FF_CSV_LEGACY')
ON_ERROR = 'CONTINUE';


-- ÉTAPE 3 : Transférer vers RAW_SOINS avec HACHAGE du NIR
INSERT INTO RAW_SOINS (
  id_prestation,
  nir_adherent_hash,
  date_acte,
  code_acte,
  montant_depense,
  base_remb_securite_sociale,
  montant_vers_ro,
  montant_vers_rc,
  type_praticien
)
SELECT
  id_prestation,
  SHA2(nir_adherent, 256),          -- HACHAGE ICI avec SHA-256
  date_acte,
  code_acte,
  montant_depense,
  base_remb_securite_sociale,
  montant_vers_ro,
  montant_vers_rc,
  type_praticien
FROM RAW_SOINS_STAGING;

-- ÉTAPE 4 : DÉTRUIRE la table staging pour sécurité
DROP TABLE RAW_SOINS_STAGING;

---------------------------------------------------------------
-- 4. INGESTION JSON – LOGS
---------------------------------------------------------------

COPY INTO RAW_LOGS (raw_json_text)
FROM @s3_mutuelle_stage/logs/
FILE_FORMAT = (FORMAT_NAME = 'FF_JSON_NDJSON')
ON_ERROR = 'CONTINUE';

---------------------------------------------------------------
-- 5. INGESTION AVRO – CONTRATS
---------------------------------------------------------------

COPY INTO RAW_CONTRATS (raw_avro)
FROM @s3_mutuelle_stage/contrats
FILE_FORMAT = (FORMAT_NAME = 'FF_AVRO')
ON_ERROR = 'CONTINUE';
