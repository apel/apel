-- ============================================================================
-- APEL UPDATE SCRIPT FOR ACCELERATOR SCHEMA
-- This script contains a SQL block that can update
-- APEL version 3.0.0 databases of the following types to x.x.x:
--  - Accelerator Accounting Database
--
-- Run this script against the accelerator database
--
-- This script will:
--  - Shorten BenchmarkType to VARCHAR(50) in AcceleratorRecords and
--    AcceleratorSummaries
--  - Widen AvailableDuration and ActiveDuration to BIGINT in
--    AcceleratorSummaries
--  - Alter AcceleratorSummaries: store the site and user DN as SiteID and
--    GlobalUserNameID, add FQAN, and set a primary key matching the
--    summariser's GROUP BY. Summary rows loaded from messages are kept;
--    locally summarised rows are deleted and are recomputed on the next
--    summariser run.
--  - Recreate AcceleratorModelSummaries with the same key as
--    AcceleratorSummaries. It is derived from the summaries and is refilled
--    by GetModelSummaries.
--  - Recreate procedures:
--      ReplaceAcceleratorRecord
--      SummariseAccelerators
--      ReplaceAcceleratorSummaryRecord
--      GetModelSummaries
--  - Recreate VAcceleratorSummaries to read AcceleratorSummaries directly,
--    with the model category resolved per month
--  - Drop SiteNameLookup, which nothing uses any more
-- ============================================================================

-- -----------------------------
-- Alter AcceleratorRecords
-- -----------------------------
ALTER TABLE AcceleratorRecords
  MODIFY BenchmarkType VARCHAR(50);

-- -----------------------------
-- Alter AcceleratorSummaries
-- -----------------------------
-- Running the script a second time fails here, before any data is
-- changed.
ALTER TABLE AcceleratorSummaries
  ADD COLUMN GlobalUserNameID INT NOT NULL AFTER AssociatedRecordType,
  ADD COLUMN FQAN VARCHAR(255) NOT NULL AFTER GlobalUserNameID,
  ADD COLUMN SiteID INT NOT NULL AFTER FQAN,
  MODIFY AvailableDuration BIGINT NOT NULL,
  MODIFY ActiveDuration BIGINT,
  MODIFY BenchmarkType VARCHAR(50);

-- Rows written by the old summariser are wrong and are recomputed from
-- AcceleratorRecords on the next summariser run. Rows loaded from summary
-- messages are kept.
DELETE FROM AcceleratorSummaries WHERE PublisherDNID = 'summariser';

-- Primary key columns cannot be NULL. Set the values the summariser now
-- writes for a missing Cores or Benchmark, the value the loader stores
-- for a missing FQAN, and the IDs for the site and user DN.
UPDATE AcceleratorSummaries SET
  Cores = IFNULL(Cores, 0),
  Benchmark = IFNULL(Benchmark, 0),
  FQAN = 'None',
  GlobalUserNameID = DNLookup(GlobalUserName),
  SiteID = SiteLookup(SiteName);

ALTER TABLE AcceleratorSummaries
  DROP COLUMN GlobalUserName,
  DROP COLUMN SiteName,
  MODIFY Cores INT NOT NULL,
  MODIFY BenchmarkType VARCHAR(50) NOT NULL,
  MODIFY Benchmark DECIMAL(10,3) NOT NULL,
  DROP PRIMARY KEY,
  ADD PRIMARY KEY (Month, Year, AssociatedRecordType, GlobalUserNameID, FQAN,
                   SiteID, Count, Cores, BenchmarkType, Benchmark, Type, Model);

-- -----------------------------
-- Recreate AcceleratorModelSummaries
-- -----------------------------
-- The old table kept one user per site, month, type and model. Its rows
-- are derived from AcceleratorSummaries; GetModelSummaries refills it.
DROP TABLE IF EXISTS AcceleratorModelSummaries;
CREATE TABLE AcceleratorModelSummaries (
    UpdateTime TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    SiteID INT NOT NULL,
    FQAN VARCHAR(255) NOT NULL,
    GlobalUserNameID INT NOT NULL,
    Type VARCHAR(50) NOT NULL,
    Model VARCHAR(255) NOT NULL,
    Month INT NOT NULL,
    Year INT NOT NULL,
    Count DECIMAL(10,3) NOT NULL,
    Cores INT NOT NULL,
    AvailableDuration BIGINT NOT NULL,
    ActiveDuration BIGINT,
    AssociatedRecordType VARCHAR(50) NOT NULL,
    BenchmarkType VARCHAR(50) NOT NULL,
    Benchmark DECIMAL(10,3) NOT NULL,
    Category VARCHAR(255),

    PRIMARY KEY (Month, Year, AssociatedRecordType, GlobalUserNameID, FQAN,
                 SiteID, Count, Cores, BenchmarkType, Benchmark, Type, Model)
);

-- -----------------------------
-- Recreate procedures
-- -----------------------------
DROP PROCEDURE IF EXISTS ReplaceAcceleratorRecord;
DELIMITER //
CREATE PROCEDURE ReplaceAcceleratorRecord(
  measurementMonth INT,
  measurementYear INT,
  associatedRecordType VARCHAR(50),
  associatedRecord VARCHAR(255),
  globalUserName VARCHAR(255),
  fqan VARCHAR(255),
  SiteName VARCHAR(255),
  count DECIMAL(10,3),
  cores INT,
  activeDuration INT,
  availableDuration INT,
  benchmarkType VARCHAR(50),
  benchmark DECIMAL(10,3),
  type VARCHAR(50),
  model VARCHAR(255),
  publisherDN VARCHAR(255)
)
BEGIN
REPLACE INTO AcceleratorRecords(
  MeasurementMonth,
  MeasurementYear,
  AssociatedRecordType,
  AssociatedRecord,
  GlobalUserName,
  FQAN,
  SiteID,
  Count,
  Cores,
  ActiveDuration,
  AvailableDuration,
  BenchmarkType,
  Benchmark,
  Type,
  Model,
  PublisherDNID
)
VALUES(
  measurementMonth,
  measurementYear,
  associatedRecordType,
  associatedRecord,
  globalUserName,
  fqan,
  SiteLookup(SiteName),
  count,
  cores,
  activeDuration,
  availableDuration,
  benchmarkType,
  benchmark,
  type,
  model,
  DNLookup(publisherDN)
);
END //
DELIMITER ;

DROP PROCEDURE IF EXISTS SummariseAccelerators;
DELIMITER //
CREATE PROCEDURE SummariseAccelerators()

BEGIN
    DELETE FROM AcceleratorSummaries WHERE PublisherDNID = 'summariser';

    REPLACE INTO AcceleratorSummaries(Month, Year, AssociatedRecordType,
        GlobalUserNameID, FQAN, SiteID,
        Count, Cores, AvailableDuration, ActiveDuration,
        BenchmarkType, Benchmark, Type, Model, NumberOfRecords, PublisherDNID)
    SELECT
      MeasurementMonth,
      MeasurementYear,
      AssociatedRecordType,
      DNLookup(GlobalUserName),
      FQAN,
      SiteID,
      Count,
      IFNULL(Cores, 0),
      SUM(AvailableDuration),
      SUM(ActiveDuration),
      BenchmarkType,
      IFNULL(Benchmark, 0),
      Type,
      Model,
      COUNT(*) as NumberOfRecords,
      'summariser' as PublisherDNID
      FROM AcceleratorRecords
      GROUP BY
          MeasurementMonth, MeasurementYear,
          AssociatedRecordType,
          GlobalUserName, FQAN, SiteID,
          Count, IFNULL(Cores, 0), Type, Model,
          IFNULL(Benchmark, 0), BenchmarkType
      ORDER BY NULL;
END //
DELIMITER ;

DROP PROCEDURE IF EXISTS ReplaceAcceleratorSummaryRecord;
DELIMITER //
CREATE PROCEDURE ReplaceAcceleratorSummaryRecord(
  Month INT,
  Year INT,
  associatedRecordType VARCHAR(50),
  globalUserName VARCHAR(255),
  fqan VARCHAR(255),
  SiteName VARCHAR(255),
  count DECIMAL(10,3),
  cores INT,
  availableDuration BIGINT,
  activeDuration BIGINT,
  benchmarkType VARCHAR(50),
  benchmark DECIMAL(10,3),
  type VARCHAR(50),
  model VARCHAR(255),
  number INT,
  publisherDNID VARCHAR(255)
)
BEGIN
REPLACE INTO AcceleratorSummaries(
  Month,
  Year,
  AssociatedRecordType,
  GlobalUserNameID,
  FQAN,
  SiteID,
  Count,
  Cores,
  ActiveDuration,
  AvailableDuration,
  BenchmarkType,
  Benchmark,
  Type,
  Model,
  NumberOfRecords,
  PublisherDNID
)
VALUES(
  Month,
  Year,
  associatedRecordType,
  DNLookup(globalUserName),
  fqan,
  SiteLookup(SiteName),
  count,
  IFNULL(cores, 0),
  activeDuration,
  availableDuration,
  benchmarkType,
  IFNULL(benchmark, 0),
  type,
  model,
  number,
  publisherDNID
);
END //
DELIMITER ;

DROP PROCEDURE IF EXISTS GetModelSummaries;
DELIMITER //
CREATE PROCEDURE GetModelSummaries()
BEGIN
    REPLACE INTO AcceleratorModelSummaries (
        SiteID, FQAN, GlobalUserNameID, Type, Model, Month, Year,
        Count, Cores, AvailableDuration, ActiveDuration,
        AssociatedRecordType, BenchmarkType, Benchmark, Category)
    SELECT
      SiteLookup(VAcceleratorSummaries.SiteName),
      VAcceleratorSummaries.FQAN,
      DNLookup(VAcceleratorSummaries.GlobalUserName),
      VAcceleratorSummaries.Type,
      VAcceleratorSummaries.Model,
      VAcceleratorSummaries.Month,
      VAcceleratorSummaries.Year,
      VAcceleratorSummaries.Count,
      VAcceleratorSummaries.Cores,
      VAcceleratorSummaries.AvailableDuration,
      VAcceleratorSummaries.ActiveDuration,
      VAcceleratorSummaries.AssociatedRecordType,
      VAcceleratorSummaries.BenchmarkType,
      VAcceleratorSummaries.Benchmark,
      AcceleratorModels.Category
    FROM
      VAcceleratorSummaries,
      AcceleratorModels
    WHERE
      AcceleratorModels.Model = VAcceleratorSummaries.Model
      AND AcceleratorModels.Type = VAcceleratorSummaries.Type
      AND AcceleratorModels.Date = (
        SELECT MAX(AcceleratorModels.Date)
        FROM
          AcceleratorModels
        WHERE
          AcceleratorModels.Date <= STR_TO_DATE(CONCAT(VAcceleratorSummaries.Year,'-',VAcceleratorSummaries.Month,'-',1,' 00:00:00'),'%Y-%m-%d %T')
          AND AcceleratorModels.Model = VAcceleratorSummaries.Model
          AND AcceleratorModels.Type = VAcceleratorSummaries.Type
        )
    GROUP BY
      VAcceleratorSummaries.Model, VAcceleratorSummaries.Month,
      VAcceleratorSummaries.Year, VAcceleratorSummaries.AssociatedRecordType,
      VAcceleratorSummaries.GlobalUserName, VAcceleratorSummaries.FQAN,
      VAcceleratorSummaries.SiteName, VAcceleratorSummaries.Count,
      VAcceleratorSummaries.Cores, VAcceleratorSummaries.Type,
      VAcceleratorSummaries.Benchmark, VAcceleratorSummaries.BenchmarkType,
      AcceleratorModels.Category
    ORDER BY NULL;
END
//
DELIMITER ;

-- -----------------------------
-- Recreate view
-- -----------------------------
DROP VIEW IF EXISTS VAcceleratorSummaries;
CREATE VIEW VAcceleratorSummaries AS
    SELECT UpdateTime, Month, Year, AssociatedRecordType, userdn.name GlobalUserName, FQAN,
           site.name SiteName, Count, Cores, AvailableDuration, ActiveDuration,
           BenchmarkType, Benchmark, Type, Model, NumberOfRecords,
           (SELECT m.Category
              FROM AcceleratorModels m
              WHERE m.Model = AcceleratorSummaries.Model
                AND m.Type = AcceleratorSummaries.Type
                AND m.Date <= STR_TO_DATE(CONCAT(Year,'-',Month,'-',1,' 00:00:00'),'%Y-%m-%d %T')
              ORDER BY m.Date DESC
              LIMIT 1) Category
    FROM AcceleratorSummaries, Sites site, DNs userdn WHERE
        SiteID = site.id
        AND GlobalUserNameID = userdn.id;

-- -----------------------------
-- Drop unused function
-- -----------------------------
DROP FUNCTION IF EXISTS SiteNameLookup;
