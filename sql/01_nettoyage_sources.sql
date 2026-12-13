-- =====================================================================
-- 01 · Nettoyage des sources (dataset RATP)
-- Vues de filtrage sur le métro RATP et de correction des tables brutes
-- =====================================================================


-- ---------------------------------------------------------------------
-- Incidents ratpstatus.fr : métro seul, un enregistrement par incident
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.view_github_historique_incidents` AS
-- Sélectionner uniquement les métros
WITH historique_incidents AS (
    SELECT *
    EXCEPT (
        index_evenement,
        origine_evenement,
        id_evenement
    )
    FROM `ratp-projet-515215.RATP.Github_historique_incidents`
    WHERE mode = 'metros'
)
-- Supprimer les id_incident en double
SELECT *
FROM historique_incidents
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY id_incident
    ORDER BY date_de_d__but_de_l_incident DESC
) = 1;


-- ---------------------------------------------------------------------
-- Incidents : recalcul des durées manquantes à partir des dates
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.view_historiques_incidents_clean` AS
SELECT *
REPLACE (
  IFNULL(
    duree_incident_total__minutes_,
    TIMESTAMP_DIFF(date_de_fin_de_l_incident, date_de_d__but_de_l_incident, MINUTE)
  ) AS duree_incident_total__minutes_,

  IFNULL(
    duree_perturbation_total__minutes_,
    TIMESTAMP_DIFF(date_de_fin_de_l_incident, date_de_d__but_de_l_incident, MINUTE)
  ) AS duree_perturbation_total__minutes_,

  IFNULL(
    duree_blocage_total__minutes_,
    TIMESTAMP_DIFF(date_de_fin_de_l_incident, date_de_d__but_de_l_incident, MINUTE)
  ) AS duree_blocage_total__minutes_,

  IFNULL(
    duree_evenement_total__minutes_,
    TIMESTAMP_DIFF(date_de_fin_evenement, date_de_d__but_evenement, MINUTE)
  ) AS duree_evenement_total__minutes_
)
FROM `ratp-projet-515215.RATP.view_github_historique_incidents`;


-- ---------------------------------------------------------------------
-- Statuts des lignes : métro seul, libellé de ligne harmonisé
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.view_github_2_cleaning` AS
WITH github_2 AS (
  SELECT *,
    date_journee AS date_date,
    REGEXP_REPLACE(ligne, "Métro", "ligne") AS ligne_1
  FROM `ratp-projet-515215.RATP.Github_historique_statuts`
  WHERE mode = "metros"
)
SELECT *
EXCEPT (date_journee, ligne)
FROM github_2;


-- ---------------------------------------------------------------------
-- Validations : réseau ferré RATP métro (réseau 110, transporteur 100)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.IDFM_nb_fer_clean` AS
SELECT *
FROM `ratp-projet-515215.RATP_Intermediate.IDFM_nb_fer`
WHERE code_reseau = '110'
  AND code_transporteur = '100'
  AND date_date BETWEEN '2024-01-01' AND '2026-12-31';

CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.IDFM_profil_fer_clean` AS
SELECT *
FROM `ratp-projet-515215.RATP_Intermediate.IDFM_profil_fer_int`
WHERE code_reseau = '110'
  AND code_transporteur = '100';


-- ---------------------------------------------------------------------
-- Perception : indicateur global de perception (IGP), métro, 2024-2025
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.view_perception_clean` AS
SELECT
    ligne,
    id_line,
    annee,
    resultat AS perception
FROM `ratp-projet-515215.RATP.IDFM_indicateurs-de-perception-qs`
WHERE annee IN (2024, 2025)
  AND UPPER(mode) IN ('METRO', 'MÉTRO')
  AND indicateur = 'Indicateur Global de Perception'
ORDER BY ligne, annee;

CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.indicateurs-de-perception-qs_clean_metro` AS
SELECT *
FROM `ratp-projet-515215.RATP.IDFM_indicateurs-de-perception-qs`
WHERE mode = "Métro"
ORDER BY ligne;


-- ---------------------------------------------------------------------
-- Qualité de service : métro seul
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.indicateurs-qualite-service-parcours-voyageur_clean_metro` AS
SELECT *
FROM `ratp-projet-515215.RATP.IDFM_indicateurs-qualite-service-parcours-voyageur`
WHERE mode = "Métro";

CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.indicateurs-qualite-service-sncf-ratp_clean_metro` AS
SELECT *
FROM `ratp-projet-515215.RATP.IDFM_indicateurs-qualite-service-sncf-ratp`
WHERE transportmode = "Métro";

-- Contrôle : lignes publiées de façon groupée (« 3;3bis »), source de doublons
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.view_doublons_IDFM_indicateurs_qualite_service_parcours_voyageur` AS
WITH q1 AS (
  SELECT *
  FROM `ratp-projet-515215.RATP.IDFM_indicateurs-qualite-service-parcours-voyageur`
  WHERE mode = "Métro"
)
SELECT *
FROM q1
WHERE STRPOS(ligne, ';') > 0;


-- ---------------------------------------------------------------------
-- Matériel roulant (Wikipédia) : une ligne par ligne de métro et par année
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP.view_qualité_matériel` AS
SELECT
    Ligne,
    Mat__riel_roulant AS materiel,
    annee,
    Statut_sur_la_ligne,
    Rames_sur_la_ligne,
    _1re_mise_en_service_du_type AS mise_en_service,
    2025 - _1re_mise_en_service_du_type AS anciennete,
    Conduite,
    Roulement,
    Climatisation___ventilation AS climatisation
FROM `ratp-projet-515215.RATP.Wikipedia_rames_metro`
CROSS JOIN UNNEST([2024, 2025]) AS annee
ORDER BY Ligne, annee;
