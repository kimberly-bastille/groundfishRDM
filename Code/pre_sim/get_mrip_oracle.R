################################################################################
# Script:       get_mrip_oracle.R
# Purpose:      Pulls MRIP recreational microdata (trip, catch, size, size_b2)
#               from Oracle via the mriptacklebox package for a year range,
#               lower-cases names, stamps a pull date, forces id columns to
#               character, and writes per-element .dta files plus a combined .Rds.
# Inputs:       Command-line args: mrip_calibration_year  first_year last_year. Live Oracle connection
#               (mriptacklebox's nefscdb_con).
# Outputs:      <gf.data.dir>/miscellaneous/mrip_{trip,catch,size,size_b2}.dta and
#               mrip_pull<today>.Rds.
# Dependencies: Sources developer_setup.R (for gf.data.dir). Requires Oracle
#               access.
# Pipeline:     Step 2 of model_wrapper.do (gated by pull_MRIP), invoked via
#               `rscript using ... args(mrip_calibration_year first_yr last)`, and followed immediately by
#               tidyup_mrip_data_fromR.do. Also runnable standalone:
#               Rscript get_mrip_oracle.R cal_2018 2023 2025.
#
#NOTE:          The size_b2 is drawn exclusively from headboats, therefore size_b2
#                 is not affected by the 2026 recalibration. Back calibrated (_CAL2018)
#                 is identical to _CAL2026 data FOR THIS TABLE.
################################################################################


# Define arguments
args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 3) {
  stop("Error: This script requires exactly three arguments.", call. = FALSE)
}

#read in arguments. Ensure they are numeric
mrip_calibration_year  <- as.numeric(sub("cal_","",args[1]))
first_yr  <- as.numeric(args[2])
last_yr   <-  as.numeric(args[3])

# Show them, just in case.
cat("MRIP Calibration Year:", mrip_calibration_year, "\n")
cat("First Year:", first_yr, "\n")
cat("Last Year:", last_yr, "\n")


# Load libraries
# install the main branch
#remotes::install_github("NEFSC/READ-PDB-mriptacklebox")
#

library("here")
library("mriptacklebox")
library("ROracle")
library("tidyverse")
library("DBI")
library("glue")
library("haven")
library("conflicted")
conflicts_prefer(dplyr::filter)
conflicts_prefer(dplyr::lag)


# standard "here", username setup, and paths
here::i_am("Code/pre_sim/get_mrip_oracle.R")
source(here("Code", "helpers", "developer_setup.R"))
output_folder<-file.path(gf.data.dir, "miscellaneous")

#for help with versioning
todaysdate<-Sys.Date()

# Connect to Oracle
drv<-dbDriver("Oracle")
con_name<-eval(nefscdb_con)


yearlist<-first_yr:last_yr
wavelist<-1:6

# pull data and then disconnect
message("Pulling MRIP microdata from Oracle (this can take a while) ...")
mrip_pull <- mrip_microdata(
  years = yearlist, waves = wavelist,
  typ = c('trip', 'catch', 'size'),
  format = c('nefsc_db'),
  nefsc_db_con=con_name,
  calibration_year=mrip_calibration_year
)

# patch in size_b2 from the 2026
cal2026 <- mrip_microdata(
    years = yearlist, waves = wavelist,
    typ = c('size', 'size_b2'),
    format = c('nefsc_db'),
    nefsc_db_con=con_name,
    calibration_year=2026
  )

size_b2<-cal2026$size_b2
size<-cal2026$size

  # check that columns match
    setdiff(names(size), names(mrip_pull$size))
    setdiff(names(mrip_pull$size), names(size))


  # check the b2 columns match
   setdiff(names(size_b2), names(mrip_pull$size))
   setdiff(names(mrip_pull$size), names(size_b2))
  #  there are some column names in the _CAL2018 version of size that are not in the
  #  cal2026 version of size or size_b2
  #  just two differences, and only 1 that matters
  # mpw<-mrip_pull$size %>%
  #   select(-c(WGT, WGT_IMP, VAR_ID, ARX_METHOD, ALT_FLAG, IMP_REC, ZIP))
  #
  # type_compare <- tibble(
  #      column = names(mpw),
  #      size = map_chr(mpw, ~ class(.x)[1]),
  #      patch = map_chr(size_b2[names(mpw)], ~ class(.x)[1])
  #   ) %>%
  #    mutate(mismatch = size != patch)
  #
  # type_compare %>% filter(mismatch)

#    MONTH column in mrip_pull$size  is a zero-filled character
   table(nchar(mrip_pull$size$MONTH), useNA = "ifany")

  size_b2<-size_b2 %>%
    mutate(MONTH = stringr::str_pad(MONTH, width = 2, pad = "0"))

  mrip_pull$size_b2<-size_b2



dbDisconnect(con_name)


# append a mrip_pull_date column (today's date) to every element, formatted as
# "Month DD, YYYY" (the %B %d, %Y example renders e.g. as "July 16, 2026")
mrip_pull <- map(mrip_pull, ~ mutate(
  .x, MRIP_PULL_DATE =as.character(format(todaysdate,"%B %d, %Y") ) )
)

# append the mrip_pull_date to the mrip_pull list as a tibble

datestamp<-as_tibble(todaysdate)
colnames(datestamp)<-"mrip_pull_date"
mrip_pull$mrip_pull_date<-datestamp

# write this to an rds file.
write_rds(mrip_pull, file=file.path(output_folder, glue("mrip_pull{todaysdate}.Rds")))

message("First Year in Data: ",first_yr)
message("Last Year in Data: ",last_yr)

message("MRIP data successfully pulled on: ", format(todaysdate,"%B %d, %Y") )



# A little data munging
# Downstream stata code needs to be in all caps and we need to ensure the date formats are done properly
# all lower case

mrip_pull$mrip_pull_date<-NULL

mrip_pull <- map(mrip_pull, ~rename_with(.x, tolower)
                 )

#force certain things to character
mrip_pull <- map(
  mrip_pull,
  ~ mutate(
    .x,
    across(c(strat_id, psu_id, id_code), as.character),
    across(any_of("zip"), ~ stringr::str_pad(as.character(.x), 5, pad = "0"))
  )
)

# write all the elements of x to a dta file
walk2(mrip_pull, names(mrip_pull), ~ write_dta(
  .x,
  path=file.path(output_folder, glue("mrip_{.y}.dta"))
  )
)


