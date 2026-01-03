/* ============================================================
   PROJET : MutuelleProtect – Pipeline AssurSanté 360
   FICHIER : 03_transformation_silver.sql
   OBJECTIF :
   - Nettoyer les données BRONZE
   - Appliquer les règles de qualité
   - Produire des tables SILVER cohérentes
   ============================================================ */

USE ROLE SYSADMIN;
USE DATABASE MUTUELLE_PROTECT;
USE SCHEMA SILVER;

---------------------------------------------------------------
-- 0. SÉQUENCES TECHNIQUES
---------------------------------------------------------------

CREATE SEQUENCE IF NOT EXISTS SEQ_SILVER_SOINS START = 1 INCREMENT = 1;
CREATE SEQUENCE IF NOT EXISTS SEQ_SILVER_SIMULATIONS START = 1 INCREMENT = 1;
CREATE SEQUENCE IF NOT EXISTS SEQ_SILVER_CONTRATS START = 1 INCREMENT = 1;

---------------------------------------------------------------
-- 1. SILVER_SOINS (CSV)
---------------------------------------------------------------

CREATE OR REPLACE TABLE SILVER_SOINS AS
WITH base_clean AS (
  SELECT
    SEQ_SILVER_SOINS.NEXTVAL AS soin_id,
    id_prestation,
    nir_adherent_hash,

    TRY_TO_DATE(date_acte, 'DD/MM/YYYY') AS date_acte,
    UPPER(TRIM(code_acte)) AS code_acte,
    UPPER(TRIM(type_praticien)) AS type_praticien,

    ABS(montant_depense) AS montant_depense,
    ABS(base_remb_securite_sociale) AS base_remb_securite_sociale,
    ABS(montant_vers_ro) AS montant_vers_ro,
    ABS(montant_vers_rc) AS montant_vers_rc,

    CASE WHEN montant_depense < 0 THEN TRUE ELSE FALSE END AS was_regularisation,

    _loaded_at
  FROM BRONZE.RAW_SOINS
  WHERE
    TRY_TO_DATE(date_acte, 'DD/MM/YYYY') IS NOT NULL
    AND TRY_TO_DATE(date_acte, 'DD/MM/YYYY') <= CURRENT_DATE()
    AND code_acte IS NOT NULL AND TRIM(code_acte) <> ''
    AND type_praticien IS NOT NULL AND TRIM(type_praticien) <> ''
    AND montant_depense IS NOT NULL
    AND montant_vers_ro IS NOT NULL
    AND montant_vers_rc IS NOT NULL
    AND LENGTH(nir_adherent_hash) = 64

  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY
      id_prestation,
      date_acte,
      code_acte,
      montant_depense,
      type_praticien
    ORDER BY _loaded_at DESC
  ) = 1
)

SELECT
  soin_id,
  id_prestation,
  nir_adherent_hash,
  date_acte,

  CASE
    WHEN type_praticien = 'GENERALISTE' THEN 'CS'
    WHEN type_praticien = 'OPHTALMO'     THEN 'OPT01'
    WHEN type_praticien = 'DENTISTE'     THEN 'DEN05'
    ELSE code_acte
  END AS code_acte,

  montant_depense,
  base_remb_securite_sociale,
  montant_vers_ro,
  montant_vers_rc,
  type_praticien,

  GREATEST(
    montant_depense - (montant_vers_ro + montant_vers_rc),
    0
  ) AS reste_a_charge,

  CASE
    WHEN (montant_depense - (montant_vers_ro + montant_vers_rc)) < 0
    THEN TRUE ELSE FALSE
  END AS is_suspicious,

  was_regularisation AS is_regularisation,
  CURRENT_TIMESTAMP() AS _processed_at
FROM base_clean;


SELECT id_prestation,count(id_prestation) as nb_prestation
from silver_soins
group by id_prestation
having nb_prestation > 1
order by nb_prestation desc;
---------------------------------------------------------------
-- 2. SILVER_SIMULATIONS (JSON)
---------------------------------------------------------------

CREATE OR REPLACE TABLE SILVER_SIMULATIONS AS
WITH parsed AS (
  SELECT
    TRY_PARSE_JSON(raw_json_text) AS json_data
  FROM BRONZE.RAW_LOGS
  WHERE TRY_PARSE_JSON(raw_json_text) IS NOT NULL
)

SELECT
  SEQ_SILVER_SIMULATIONS.NEXTVAL AS simulation_id,

  json_data:trace_id::STRING AS trace_id,
  json_data:contract_id::STRING AS contract_id,
  json_data:user_hash::STRING AS user_hash,
  json_data:action_type::STRING AS action_type,

  json_data:simulation_details:category::STRING AS category,
  json_data:simulation_details:equipment_price::FLOAT AS equipment_price,

  TRY_TO_TIMESTAMP(json_data:timestamp_utc::STRING) AS timestamp_utc,

  -- IMPORTANT : indicateur de rattachement bénéficiaire
  CASE
    WHEN json_data:contract_id IS NULL THEN TRUE
    ELSE FALSE
  END AS is_orphan_simulation,

  CURRENT_TIMESTAMP() AS _processed_at
FROM parsed
WHERE
  json_data:action_type::STRING = 'simulate_refund'
  AND json_data:simulation_details:category::STRING = 'OPTICAL'
  -- FILTRE 2 : Contract_id obligatoire pour la jointure avec SILVER_CONTRATS
  AND json_data:contract_id::STRING IS NOT NULL
  AND json_data:contract_id::STRING != ''
  AND json_data:simulation_details:equipment_price::FLOAT > 0
  AND json_data:trace_id IS NOT NULL;

---------------------------------------------------------------
-- 3. SILVER_CONTRATS (AVRO)
---------------------------------------------------------------

CREATE OR REPLACE TABLE SILVER_CONTRATS AS
SELECT
  SEQ_SILVER_CONTRATS.NEXTVAL AS contrat_sk,

  raw_avro:contract_id::STRING AS contract_id,
  SHA2(raw_avro:nir_main_member::STRING, 256) AS nir_main_member_hash,
  UPPER(TRIM(raw_avro:offer_level::STRING)) AS offer_level,

  TO_DATE(
    TO_TIMESTAMP_NTZ(raw_avro:subscription_date::NUMBER)
  ) AS subscription_date,

  CURRENT_TIMESTAMP() AS _processed_at
FROM BRONZE.RAW_CONTRATS
WHERE
  raw_avro:contract_id IS NOT NULL
  AND raw_avro:nir_main_member IS NOT NULL
  AND raw_avro:offer_level IS NOT NULL
  AND TO_DATE(
        TO_TIMESTAMP_NTZ(raw_avro:subscription_date::NUMBER)
      ) <= CURRENT_DATE();

select * from silver_contrats where contract_id is null;

---------------------------------------------------------------
-- 4. CONTRÔLES RAPIDES
---------------------------------------------------------------

SELECT 'SILVER_SOINS' AS table_name, COUNT(*) FROM SILVER_SOINS
UNION ALL
SELECT 'SILVER_SIMULATIONS', COUNT(*) FROM SILVER_SIMULATIONS
UNION ALL
SELECT 'SILVER_CONTRATS', COUNT(*) FROM SILVER_CONTRATS;

---------------------------------------------------------------
-- 5. SILVER_BENEFICIAIRES
---------------------------------------------------------------

CREATE OR REPLACE SEQUENCE SEQ_SILVER_BENEFICIAIRES;

---------------------------------------------------------------
-- 5. SILVER_BENEFICIAIRES
---------------------------------------------------------------
CREATE OR REPLACE SEQUENCE SEQ_SILVER_BENEFICIAIRES;

CREATE OR REPLACE TABLE SILVER_BENEFICIAIRES AS
SELECT
  SEQ_SILVER_BENEFICIAIRES.NEXTVAL AS beneficiary_id,
  raw_avro:contract_id::STRING AS contract_id,
  UPPER(TRIM(b.value:first_name::STRING)) AS first_name,
  b.value:birth_year::NUMBER AS birth_year,
  UPPER(TRIM(b.value:relation::STRING)) AS relation_type,
  CURRENT_TIMESTAMP() AS _processed_at
FROM BRONZE.RAW_CONTRATS,
     LATERAL FLATTEN(input => raw_avro:beneficiaries) b
WHERE
  raw_avro:contract_id IS NOT NULL
  AND raw_avro:contract_id::STRING <> '';


