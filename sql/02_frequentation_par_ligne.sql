-- =====================================================================
-- 02 · Fréquentation par ligne (dataset RATP)
-- Aucune source ne publie les voyages par ligne et par mois :
-- ils sont reconstitués à partir des validations par station
-- et des totaux annuels de l'OMNIL.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. Rattacher chaque station (arrêt des validations) à ses lignes
--    Méthode : identifiant de gare, à défaut zone de correspondance (ZdC)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP.ref_arret_ligne_metro` AS
WITH v AS (
  SELECT CODE_STIF_ARRET AS arret,
         ANY_VALUE(LIBELLE_ARRET) AS libelle_arret,
         ARRAY_AGG(DISTINCT ID_ZDC) AS zdcs
  FROM `ratp-projet-515215.RATP.IDFM_nb_fer`
  WHERE JOUR >= '2024-01-01'
    AND CODE_STIF_TRNS = '100' AND CODE_STIF_RES = '110'
    AND CODE_STIF_ARRET != 'ND'
  GROUP BY 1
),
vz AS (SELECT DISTINCT arret, z AS zdc FROM v, UNNEST(zdcs) AS z),
e AS (
  SELECT CAST(id_gares AS STRING) AS id_gare,
         CAST(id_ref_zdc AS STRING) AS zdc,
         indice_lig AS ligne
  FROM `ratp-projet-515215.RATP.IDFM_emplacement-des-gares-idf`
  WHERE mode = 'METRO' AND exploitant = 'RATP'
),
d  AS (SELECT e.*, v.arret FROM e LEFT JOIN v ON v.arret = e.id_gare),
z2 AS (SELECT zdc, ARRAY_AGG(DISTINCT arret IGNORE NULLS) AS a FROM d GROUP BY 1),
z3 AS (SELECT zdc, ARRAY_AGG(DISTINCT arret) AS a FROM vz GROUP BY 1),
r AS (
  SELECT d.id_gare, d.ligne,
    CASE
      WHEN d.id_gare = '1853' THEN '44057'
      WHEN d.arret IS NOT NULL THEN d.arret
      WHEN ARRAY_LENGTH(z2.a) = 1 THEN z2.a[OFFSET(0)]
      WHEN ARRAY_LENGTH(z3.a) = 1 THEN z3.a[OFFSET(0)]
    END AS arret,
    CASE
      WHEN d.id_gare = '1853' THEN 'correction_manuelle'
      WHEN d.arret IS NOT NULL THEN 'id'
      WHEN ARRAY_LENGTH(z2.a) = 1 THEN 'zdc_emplacement'
      WHEN ARRAY_LENGTH(z3.a) = 1 THEN 'zdc_validation'
    END AS methode_rattachement
  FROM d
  LEFT JOIN z2 USING (zdc)
  LEFT JOIN z3 USING (zdc)
),
arret_ligne AS (
  SELECT arret, ligne, MIN(methode_rattachement) AS methode_rattachement
  FROM r
  WHERE arret IS NOT NULL
  GROUP BY 1, 2
)
SELECT a.arret, v.libelle_arret, a.ligne,
       COUNT(*) OVER (PARTITION BY a.arret) AS nb_lignes_arret,
       a.methode_rattachement
FROM arret_ligne a
JOIN v USING (arret);


-- ---------------------------------------------------------------------
-- 2. Voyages annuels par ligne publiés par l'OMNIL (millions)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP.ref_voyages_annuels_metro_ligne` AS
SELECT ligne, annee, voyages_millions
FROM UNNEST([
  STRUCT('1' AS ligne, 2022 AS annee, 152.87 AS voyages_millions),
  ('1', 2023, 165.80), ('1', 2024, 168.05), ('1', 2025, 168.74),
  ('2', 2022, 87.69), ('2', 2023, 92.45), ('2', 2024, 91.52), ('2', 2025, 92.26),
  ('3', 2022, 79.11), ('3', 2023, 84.61), ('3', 2024, 85.57), ('3', 2025, 80.42),
  ('3bis', 2022, 1.44), ('3bis', 2023, 1.37), ('3bis', 2024, 1.50), ('3bis', 2025, 1.42),
  ('4', 2022, 138.03), ('4', 2023, 151.69), ('4', 2024, 161.04), ('4', 2025, 167.46),
  ('5', 2022, 98.23), ('5', 2023, 100.34), ('5', 2024, 102.48), ('5', 2025, 105.23),
  ('6', 2022, 95.98), ('6', 2023, 99.67), ('6', 2024, 101.58), ('6', 2025, 100.48),
  ('7', 2022, 111.69), ('7', 2023, 118.91), ('7', 2024, 121.13), ('7', 2025, 118.94),
  ('7bis', 2022, 2.88), ('7bis', 2023, 3.23), ('7bis', 2024, 3.50), ('7bis', 2025, 3.39),
  ('8', 2022, 91.82), ('8', 2023, 95.77), ('8', 2024, 104.63), ('8', 2025, 105.54),
  ('9', 2022, 123.52), ('9', 2023, 131.00), ('9', 2024, 133.24), ('9', 2025, 128.77),
  ('10', 2022, 38.65), ('10', 2023, 42.00), ('10', 2024, 43.58), ('10', 2025, 43.73),
  ('11', 2022, 39.94), ('11', 2023, 39.65), ('11', 2024, 43.06), ('11', 2025, 52.37),
  ('12', 2022, 75.14), ('12', 2023, 82.83), ('12', 2024, 85.73), ('12', 2025, 84.04),
  ('13', 2022, 104.33), ('13', 2023, 109.87), ('13', 2024, 115.66), ('13', 2025, 117.63),
  ('14', 2022, 97.99), ('14', 2023, 92.24), ('14', 2024, 116.55), ('14', 2025, 152.21)
]);


-- ---------------------------------------------------------------------
-- 3. Voyageurs mensuels estimés par ligne
--    2024-2025 : total annuel OMNIL × part du mois dans les validations
--    2026      : même mois 2025 × évolution des validations 2026/2025
--    Stations à plusieurs lignes : validations réparties au prorata
--    du trafic annuel ; le profil mensuel privilégie les stations
--    desservies par une seule ligne.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP.voyageurs_mensuels_metro_ligne` AS
WITH
val AS (
  SELECT DATE_TRUNC(JOUR, MONTH) AS mois,
         CODE_STIF_ARRET AS arret,
         SUM(NB_VALD) AS vald
  FROM `ratp-projet-515215.RATP.IDFM_nb_fer`
  WHERE JOUR BETWEEN '2024-01-01' AND '2026-06-30'
    AND CODE_STIF_TRNS = '100' AND CODE_STIF_RES = '110'
  GROUP BY 1, 2
),
cle AS (
  SELECT m.arret, m.ligne, m.nb_lignes_arret, an AS annee,
         p.voyages_millions
           / SUM(p.voyages_millions) OVER (PARTITION BY m.arret, an) AS part_cle
  FROM `ratp-projet-515215.RATP.ref_arret_ligne_metro` AS m
  CROSS JOIN UNNEST([2024, 2025, 2026]) AS an
  JOIN `ratp-projet-515215.RATP.ref_voyages_annuels_metro_ligne` AS p
    ON p.ligne = m.ligne AND p.annee = LEAST(an, 2025)
),
val_ligne AS (
  SELECT v.mois,
         EXTRACT(YEAR FROM v.mois) AS annee,
         c.ligne,
         SUM(IF(c.nb_lignes_arret = 1, v.vald, 0)) AS validations_stations_mono,
         SUM(v.vald * c.part_cle) AS validations_reparties
  FROM val AS v
  JOIN cle AS c
    ON c.arret = v.arret AND c.annee = EXTRACT(YEAR FROM v.mois)
  GROUP BY 1, 2, 3
),
profil AS (
  SELECT *,
    COALESCE(
      SAFE_DIVIDE(validations_stations_mono,
                  SUM(validations_stations_mono) OVER (PARTITION BY ligne, annee)),
      SAFE_DIVIDE(validations_reparties,
                  SUM(validations_reparties) OVER (PARTITION BY ligne, annee))
    ) AS part_mois_dans_annee
  FROM val_ligne
),
annees_completes AS (
  SELECT p.*,
         a.voyages_millions AS voyages_annuels_omnil_millions,
         a.voyages_millions * 1e6 * p.part_mois_dans_annee AS voyageurs_estimes,
         'total annuel OMNIL x part du mois' AS methode_estimation
  FROM profil AS p
  JOIN `ratp-projet-515215.RATP.ref_voyages_annuels_metro_ligne` AS a
    ON a.ligne = p.ligne AND a.annee = p.annee
  WHERE p.annee IN (2024, 2025)
),
annee_2026 AS (
  SELECT p.* REPLACE (CAST(NULL AS FLOAT64) AS part_mois_dans_annee),
         CAST(NULL AS FLOAT64) AS voyages_annuels_omnil_millions,
         b.voyageurs_estimes
           * COALESCE(
               SAFE_DIVIDE(p.validations_stations_mono, b.validations_stations_mono),
               SAFE_DIVIDE(p.validations_reparties, b.validations_reparties)
             ) AS voyageurs_estimes,
         'mois 2025 x évolution des validations 2026/2025' AS methode_estimation
  FROM profil AS p
  JOIN annees_completes AS b
    ON b.ligne = p.ligne
   AND b.mois = DATE_SUB(p.mois, INTERVAL 1 YEAR)
  WHERE p.annee = 2026
),
resultat AS (
  SELECT * FROM annees_completes
  UNION ALL
  SELECT * FROM annee_2026
)
SELECT
  r.mois,
  r.annee,
  EXTRACT(MONTH FROM r.mois) AS num_mois,
  r.ligne,
  pl.ligne_ratpstatus,
  pl.id_line AS id_ligne_idfm,
  ROUND(r.validations_stations_mono) AS validations_stations_mono,
  ROUND(r.validations_reparties) AS validations_reparties,
  ROUND(r.part_mois_dans_annee, 5) AS part_mois_dans_annee,
  r.voyages_annuels_omnil_millions,
  ROUND(r.voyageurs_estimes) AS voyageurs_estimes,
  ROUND(SAFE_DIVIDE(r.voyageurs_estimes, r.validations_reparties), 3) AS ratio_voyageurs_par_validation,
  r.methode_estimation,
  r.mois BETWEEN '2024-04-01' AND '2026-06-01' AS dans_periode_incidents
FROM resultat AS r
LEFT JOIN `ratp-projet-515215.RATP.pont_ligne` AS pl
  ON pl.code_omnil = r.ligne AND pl.mode = 'Métro';
