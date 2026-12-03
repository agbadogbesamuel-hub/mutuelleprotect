/* ============================================================
   PROJET : MutuelleProtect – Pipeline AssurSanté 360
   FICHIER : 01_setup_environment.sql
   OBJECTIF :
   - Créer la base Snowflake
   - Configurer l’intégration sécurisée avec AWS S3
   - Créer le stage externe pour ingestion BRONZE
   ============================================================ */

-----------------------------
-- 1. CREATE DATABASE
-----------------------------
USE ROLE SYSADMIN;
USE DATABASE MUTUELLE_PROTECT;
USE SCHEMA BRONZE;


CREATE OR REPLACE DATABASE MUTUELLE_PROTECT
  COMMENT = 'Projet Pipeline AssurSanté 360 - Data Engineering';

-----------------------------
-- 2. CREATE SCHEMAS
-----------------------------

-- BRONZE : données brutes (RAW)
-- SILVER : données nettoyées et enrichies
-- GOLD   : datamart final

USE DATABASE MUTUELLE_PROTECT;

CREATE OR REPLACE SCHEMA BRONZE;
  

CREATE OR REPLACE SCHEMA SILVER;
  

CREATE OR REPLACE SCHEMA GOLD;

---------------------------------------------------------------
-- 4. CRÉATION DE LA STORAGE INTEGRATION (S3)
---------------------------------------------------------------
USE ROLE ACCOUNTADMIN;
USE SCHEMA BRONZE;

CREATE OR REPLACE STORAGE INTEGRATION s3_mutuelle_int
  TYPE = EXTERNAL_STAGE
  STORAGE_PROVIDER = S3
  ENABLED = TRUE
  STORAGE_AWS_ROLE_ARN = 'arn:aws:iam::000000000000:role/dummy-role' -- ARN temporaire
  STORAGE_ALLOWED_LOCATIONS = ('s3://mutuelle-sensitive-landing-demo/');

---------------------------------------------------------------
-- 5. Recuperation des infos snowflake 
---------------------------------------------------------------
DESC STORAGE INTEGRATION s3_mutuelle_int;

---------------------------------------------------------------
-- 6. ASSOCIATION DU ROLE AWS À SNOWFLAKE
---------------------------------------------------------------
ALTER STORAGE INTEGRATION s3_mutuelle_int
SET STORAGE_AWS_ROLE_ARN =
'arn:aws:iam::<AWS_ACCOUNT_ID>:role/snowflake-mutuelle-role';

---------------------------------------------------------------
-- 7. CRÉATION DU STAGE EXTERNE S3
---------------------------------------------------------------
CREATE OR REPLACE STAGE s3_mutuelle_stage
  URL = 's3://mutuelle-sensitive-landing-demo/'
  STORAGE_INTEGRATION = s3_mutuelle_int
  COMMENT = 'Landing Zone S3 – MutuelleProtect';

-- Test Final pour checker mes fichiers
LIST @s3_mutuelle_stage;
