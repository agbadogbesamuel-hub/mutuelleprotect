/* ============================================================
   PROJET : MutuelleProtect – Pipeline AssurSanté 360
   FICHIER : 04_datamart_gold.sql
   OBJECTIF :
   - Créer la vue métier GOLD_ANALYSE_RAC_OPTIQUE
   - Joindre SOINS + CONTRATS + SIMULATIONS
   - Analyser le Reste à Charge par gamme d'offre
   ============================================================ */

USE ROLE SYSADMIN;
USE DATABASE MUTUELLE_PROTECT;
USE SCHEMA GOLD;

CREATE OR REPLACE VIEW GOLD_ANALYSE_RAC_OPTIQUE AS
SELECT
  c.offer_level AS gamme_contrat,

  -- -- SOINS RÉELS
  COUNT(DISTINCT s.soin_id) AS nb_prestations_optique,
  ROUND(AVG(s.montant_depense), 2) AS prix_moyen_reel,
  ROUND(AVG(s.reste_a_charge), 2) AS rac_moyen,

  -- SIMULATIONS APP
  COUNT(DISTINCT sim.simulation_id) AS nb_simulations,
  ROUND(AVG(sim.equipment_price), 2) AS prix_moyen_simule,

  -- COMPARAISON
  ROUND(
    AVG(sim.equipment_price) - AVG(s.montant_depense),
    2
  ) AS ecart_simule_vs_reel

FROM SILVER.SILVER_SOINS s

JOIN SILVER.SILVER_CONTRATS c
  ON s.nir_adherent_hash = c.nir_main_member_hash

LEFT JOIN SILVER.SILVER_SIMULATIONS sim
  ON c.contract_id = sim.contract_id
  AND sim.category = 'OPTICAL'

WHERE
  s.code_acte = 'OPT01'  -- uniquement soins optiques
  and  s.is_suspicious = FALSE

GROUP BY
  c.offer_level

ORDER BY
  ecart_simule_vs_reel DESC;