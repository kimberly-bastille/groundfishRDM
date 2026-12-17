################################################################################
# Script:       get_svdbs_data.R
# Purpose:      Pulls survey(svdbs) data from Oracle
#
# Inputs:       Live Oracle connection with the ability to select on SVDBS
#
# Outputs:      gf.data.dir/miscellaneous/NEFSC_trawl_hadd.csv,
#               gf.data.dir/miscellaneous/NEFSC_trawl_cod.csv,
#               gf.data.dir/miscellaneous/NEFSC_cruises.csv,
# Dependencies: Sources developer_setup.R (for gf.data.dir). Requires Oracle
#               access.
# Pipeline:     Part of initial data setup. Gated by get_svdbs_data.  csv files
#               are used by catch_at_length_projections.do
################################################################################

library("here")
library("ROracle")
library("tidyverse")
library("DBI")
library("glue")
library("conflicted")
conflicts_prefer(dplyr::filter)



# Define arguments
args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 1) {
  stop("Error: This script requires exactly one argument.", call. = FALSE)
}


#read in arguments. Ensure they are numeric
num_surveys<-as.numeric(args[1])


# standard "here", username setup, and paths
here::i_am("Code/pre_sim/get_mrip_site_list.R")
source(here("Code", "helpers", "developer_setup.R"))
output_folder<-file.path(gf.data.dir, "miscellaneous")

#for help with versioning
todaysdate<-Sys.Date()

# Connect to Oracle
drv<-dbDriver("Oracle")
con_name<-eval(nefscdb_con)

# Pick Bottomtrawl survey (10) and Mass Inshore DMF (11)
cruises<-glue("select cruise6, purpose_code, season, year from svdbs.svdbs_cruises
              where year>=2020 and
              purpose_code in (10,11) and
              status_code=10 and
              season in ('SPRING', 'FALL')
              order by cruise6")
NEFSC_cruises<-dbGetQuery(con_name, cruises)

# Pick the rows with the "num_surveys" largest values of CRUISE6, by PURPOSE_CODE
# This gets the most recent Cruises.
NEFSC_cruises<-NEFSC_cruises %>%
  group_by(PURPOSE_CODE) %>%
  arrange(CRUISE6, .by_group=TRUE)%>%
  slice_tail(n=num_surveys)

NEFSC_cruise_list<-NEFSC_cruises %>%
  pull(CRUISE6)

# Pick Cod and haddock data from Bottomtrawl survey (10) and Mass Inshore DMF (11)

querystring<-glue("select cruise6, stratum, svspp,length, age, count(nvl(age,0)) as count from SVDBS.FSCS_SVBIO
        where cruise6 in
            (select distinct cruise6 from svdbs.svdbs_cruises
                where purpose_code in(10,11) and
                status_code=10 and
                season in ( 'SPRING', 'FALL')) and
           svspp in(73,74) and
           cruise6>=202001 and
		       ((stratum between 01240 and 01280) or
		            (stratum between 01340 and 01400) or
	          	  (stratum in(3590, 3600, 3640, 3650, 3660, 3750)) ) and
          age is not null
          group by svspp, cruise6, stratum, length, age")




message("Pulling svdbs_data")
NEFSC_trawl<-dbGetQuery(con_name, querystring)


NEFSC_trawl_cod<-NEFSC_trawl %>%
  filter(SVSPP=="073") %>%
  filter(CRUISE6 %in% NEFSC_cruise_list)


NEFSC_trawl_haddock<-NEFSC_trawl %>%
  filter(SVSPP=="074")%>%
  filter(CRUISE6 %in% NEFSC_cruise_list)



# NEFSC_trawl_haddock<-dbGetQuery(con_name, querystring)

dbDisconnect(con_name)

write_csv(NEFSC_trawl_cod, file=file.path(output_folder, "NEFSC_trawl_cod.csv"))
write_csv(NEFSC_trawl_haddock, file=file.path(output_folder, "NEFSC_trawl_haddock.csv"))
write_csv(NEFSC_cruises, file=file.path(output_folder, "NEFSC_cruises.csv"))

