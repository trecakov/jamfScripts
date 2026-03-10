#!/bin/bash
#
# Jamf App Usage Report v1
# Output: One CSV row per computer per day
# Columns: Computer Name, Username, Date, Total Duration (Minutes), Total Duration (Formatted), Applications
#
# Usage:
#   ./jamf_app_usage.sh --start YYYY-MM-DD --end YYYY-MM-DD --output ReportName [FILTER] [OPTIONS]
#
# Filters (pick one):
#   --all                    All computers
#   --smartgroup "Name"      Filter by Jamf Smart Group name
#   --department "Name"      Filter by department
#   --id 42                  Single computer by Jamf ID
#   --name "hostname"        Single computer by name
#
# Options:
#   --per-computer           One CSV file per computer saved to Desktop/ReportName/
#   --sum                    Add summary row with total duration
#

URL=""
CLIENT_ID=""
CLIENT_SECRET=""

################################################################################
# 1. Parse CLI arguments
################################################################################
startDate=""
endDate=""
outputName=""
smartGroup=""
department=""
computerID_arg=""
computerName_arg=""
filterAll=false
perComputer=false
addSum=false

usage() {
    echo "Usage: $0 --start YYYY-MM-DD --end YYYY-MM-DD --output Name [FILTER] [OPTIONS]"
    echo ""
    echo "Filters (pick one):"
    echo "  --all                    All computers"
    echo "  --smartgroup \"Name\"      Smart Group name"
    echo "  --department \"Name\"      Department name"
    echo "  --id 42                  Computer by Jamf ID"
    echo "  --name \"hostname\"        Computer by name"
    echo ""
    echo "Options:"
    echo "  --per-computer           One CSV per computer"
    echo "  --sum                    Add summary totals"
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --start)        startDate="$2";        shift 2 ;;
        --end)          endDate="$2";          shift 2 ;;
        --output)       outputName="$2";       shift 2 ;;
        --smartgroup)   smartGroup="$2";       shift 2 ;;
        --department)   department="$2";       shift 2 ;;
        --id)           computerID_arg="$2";   shift 2 ;;
        --name)         computerName_arg="$2"; shift 2 ;;
        --all)          filterAll=true;        shift   ;;
        --per-computer) perComputer=true;      shift   ;;
        --sum)          addSum=true;           shift   ;;
        *) echo "Unknown argument: $1"; usage ;;
    esac
done

if [[ -z "$startDate" || -z "$endDate" || -z "$outputName" ]]; then
    echo "ERROR: --start, --end, and --output are required."
    usage
fi

filter_count=0
[[ -n "$smartGroup" ]]       && ((filter_count++))
[[ -n "$department" ]]       && ((filter_count++))
[[ -n "$computerID_arg" ]]   && ((filter_count++))
[[ -n "$computerName_arg" ]] && ((filter_count++))
[[ "$filterAll" == true ]]   && ((filter_count++))

if [[ "$filter_count" -eq 0 ]]; then
    echo "ERROR: specify a filter."; usage
fi
if [[ "$filter_count" -gt 1 ]]; then
    echo "ERROR: specify only one filter."; usage
fi

if ! date -j -f "%Y-%m-%d" "$startDate" > /dev/null 2>&1; then
    echo "ERROR: --start '$startDate' not in YYYY-MM-DD format"; exit 1
fi
if ! date -j -f "%Y-%m-%d" "$endDate" > /dev/null 2>&1; then
    echo "ERROR: --end '$endDate' not in YYYY-MM-DD format"; exit 1
fi

echo "Date range:  $startDate to $endDate"
[[ -n "$smartGroup" ]]       && echo "Filter:      Smart Group = '$smartGroup'"
[[ -n "$department" ]]       && echo "Filter:      Department  = '$department'"
[[ -n "$computerID_arg" ]]   && echo "Filter:      Computer ID = '$computerID_arg'"
[[ -n "$computerName_arg" ]] && echo "Filter:      Computer Name = '$computerName_arg'"
[[ "$filterAll" == true ]]   && echo "Filter:      All computers"
[[ "$perComputer" == true ]] && echo "Mode:        One CSV per computer"
[[ "$addSum" == true ]]      && echo "Option:      Summary row enabled"

################################################################################
# 2. Output path
################################################################################
if [[ "$perComputer" == true ]]; then
    outputDir="$HOME/Desktop/${outputName}"
    mkdir -p "$outputDir"
    echo "Output dir:  $outputDir"
else
    outputFile="$HOME/Desktop/${outputName}.csv"
    tmpOutput=$(mktemp)
    echo "Output file: $outputFile"
fi

################################################################################
# 3. Python helper scripts
################################################################################
rm -f /tmp/jamf_parse_*.py /tmp/jamf_agg_*.py

tmp_parse_script=$(mktemp "/tmp/jamf_parse_${$}_XXXXXX.py")
if [[ -z "$tmp_parse_script" ]]; then echo "ERROR: mktemp failed"; exit 1; fi

cat > "$tmp_parse_script" << 'ENDPY'
import sys
import xml.etree.ElementTree as ET

xml_file = sys.argv[1]
with open(xml_file, "r", encoding="utf-8") as f:
    xml_data = f.read().strip()

if not xml_data:
    sys.exit(0)

try:
    root = ET.fromstring(xml_data)
except ET.ParseError:
    sys.exit(0)

for usage in root.findall('.//usage'):
    date_el = usage.find('date')
    if date_el is None or not date_el.text:
        continue
    date = date_el.text.strip()
    for app in usage.findall('apps/app'):
        name_el = app.find('name')
        fg_el   = app.find('foreground')
        if name_el is None or fg_el is None:
            continue
        app_name = (name_el.text or '').strip().replace(',', ';').replace('|', '-')
        try:
            fg_minutes = int(fg_el.text.strip())
        except (ValueError, AttributeError):
            fg_minutes = 0
        if fg_minutes <= 0:
            continue
        print(f"{date}|{app_name}|{fg_minutes}")
ENDPY

tmp_agg_script=$(mktemp "/tmp/jamf_agg_${$}_XXXXXX.py")
if [[ -z "$tmp_agg_script" ]]; then echo "ERROR: mktemp failed"; exit 1; fi

cat > "$tmp_agg_script" << 'ENDPY'
import sys
from collections import OrderedDict

parsed_file = sys.argv[1]
with open(parsed_file, "r", encoding="utf-8") as f:
    lines = f.read().strip().splitlines()

days = OrderedDict()
for line in lines:
    parts = line.split('|')
    if len(parts) != 3:
        continue
    date, app, mins_str = parts
    try:
        mins = int(mins_str)
    except ValueError:
        continue
    if date not in days:
        days[date] = OrderedDict()
    days[date][app] = days[date].get(app, 0) + mins

SEP = '\x1f'
for date, apps in days.items():
    total = sum(apps.values())
    app_list = ' | '.join(f"{app} ({m}m)" for app, m in apps.items())
    print(f"{date}{SEP}{app_list}{SEP}{total}")
ENDPY

################################################################################
# 4. OAuth token
################################################################################
echo "Fetching OAuth access token..."

token_response=$(/usr/bin/curl "$URL/api/v1/oauth/token" \
  --silent --request POST \
  --header "Content-Type: application/x-www-form-urlencoded" \
  --data "client_id=$CLIENT_ID&grant_type=client_credentials&client_secret=$CLIENT_SECRET")

bearer_token=$(echo "$token_response" | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')

if [[ -z "$bearer_token" ]]; then
    echo "ERROR: Failed to obtain OAuth token!"
    echo "Raw response: $token_response"
    exit 1
fi
echo "OAuth token obtained successfully."

################################################################################
# 5. Build computer list
################################################################################
echo "Fetching computer list..."
tmp_computers=$(mktemp)

fetch_all_pages() {
    local dept_filter="$1"
    local page=0
    local page_size=200
    local tmp_all
    tmp_all=$(mktemp)

    while :; do
        local page_response
        page_response=$(/usr/bin/curl \
          "$URL/api/v1/computers-inventory?section=GENERAL&section=USER_AND_LOCATION&page=$page&pageSize=$page_size" \
          --silent \
          --header "Authorization: Bearer $bearer_token" \
          --header "Accept: application/json")
        [[ -z "$page_response" ]] && break

        echo "$page_response" | /usr/bin/python3 -c "
import sys, json
data = json.load(sys.stdin)
results = data.get('results', [])
for item in results:
    cid  = str(item.get('id', '') or '')
    name = str(item.get('general', {}).get('name', '') or 'Unknown')
    user = str((item.get('userAndLocation') or {}).get('username', '') or '')
    name = name.replace('\t',' ').replace(',',';')
    user = user.strip().replace('\t',' ').replace(',',';')
    if cid:
        print(cid + '\t' + name + '\t' + user)
if not results:
    print('DONE', file=sys.stderr)
" 2>/tmp/jamf_done >> "$tmp_all"

        if grep -q 'DONE' /tmp/jamf_done 2>/dev/null; then
            rm -f /tmp/jamf_done; break
        fi
        rm -f /tmp/jamf_done
        page=$((page + 1))
    done

    if [[ -z "$dept_filter" ]]; then
        cat "$tmp_all" >> "$tmp_computers"
        rm -f "$tmp_all"
        return
    fi

    local total_all
    total_all=$(wc -l < "$tmp_all" | tr -d ' ')
    local current=0
    local tmp_df
    tmp_df=$(mktemp)
    printf '%s' "$dept_filter" > "$tmp_df"

    while IFS=$'\t' read -r cid cname cuser; do
        ((current++))
        echo -ne "\r  Checking department: $current/$total_all          "
        local loc_response
        loc_response=$(/usr/bin/curl \
          "$URL/JSSResource/computers/id/$cid/subset/Location" \
          --silent \
          --header "Authorization: Bearer $bearer_token" \
          --header "Accept: application/json")

        match=$(/usr/bin/python3 -c "
import sys, json
with open('$tmp_df') as f:
    df = f.read().strip().lower()
try:
    data = json.load(sys.stdin)
    dept = str((data.get('computer', {}).get('location') or {}).get('department', '') or '').strip().lower()
    if dept == df:
        print('match')
except Exception:
    pass
" <<< "$loc_response")

        if [[ "$match" == "match" ]]; then
            printf '%s\t%s\t%s\n' "$cid" "$cname" "$cuser" >> "$tmp_computers"
        fi
    done < "$tmp_all"

    rm -f "$tmp_all" "$tmp_df"
    echo
}

if [[ -n "$computerID_arg" ]]; then
    detail=$(/usr/bin/curl \
      "$URL/api/v1/computers-inventory/$computerID_arg?section=GENERAL&section=USER_AND_LOCATION" \
      --silent \
      --header "Authorization: Bearer $bearer_token" \
      --header "Accept: application/json")
    echo "$detail" | /usr/bin/python3 -c "
import sys, json
data = json.load(sys.stdin)
cid  = '$computerID_arg'
name = str(data.get('general', {}).get('name', '') or 'Unknown').replace('\t',' ').replace(',',';')
user = str((data.get('userAndLocation') or {}).get('username', '') or '').strip()
print(cid + '\t' + name + '\t' + user)
" >> "$tmp_computers"

elif [[ -n "$computerName_arg" ]]; then
    page=0; page_size=200; found=false
    while :; do
        page_response=$(/usr/bin/curl \
          "$URL/api/v1/computers-inventory?section=GENERAL&section=USER_AND_LOCATION&page=$page&pageSize=$page_size" \
          --silent \
          --header "Authorization: Bearer $bearer_token" \
          --header "Accept: application/json")
        [[ -z "$page_response" ]] && break
        result=$(echo "$page_response" | /usr/bin/python3 -c "
import sys, json
data = json.load(sys.stdin)
results = data.get('results', [])
target = '$computerName_arg'.strip()
for item in results:
    name = str(item.get('general', {}).get('name', '') or '')
    if name.strip() == target:
        cid  = str(item.get('id', ''))
        user = str((item.get('userAndLocation') or {}).get('username', '') or '').strip()
        name = name.replace('\t',' ').replace(',',';')
        print(cid + '\t' + name + '\t' + user)
        break
if not results:
    print('DONE', file=sys.stderr)
" 2>/tmp/jamf_done)
        if grep -q 'DONE' /tmp/jamf_done 2>/dev/null; then rm -f /tmp/jamf_done; break; fi
        rm -f /tmp/jamf_done
        if [[ -n "$result" ]]; then
            echo "$result" >> "$tmp_computers"; found=true; break
        fi
        page=$((page + 1))
    done
    if [[ "$found" == false ]]; then
        echo "ERROR: Computer '$computerName_arg' not found."; exit 1
    fi

elif [[ -n "$smartGroup" ]]; then
    tmp_groups_xml=$(mktemp)
    /usr/bin/curl "$URL/JSSResource/computergroups" \
      --silent \
      --header "Authorization: Bearer $bearer_token" \
      --header "Accept: application/xml" \
      --output "$tmp_groups_xml"

    group_id=$(/usr/bin/python3 -c "
import re, sys
import xml.etree.ElementTree as ET
with open('$tmp_groups_xml', 'r', encoding='utf-8', errors='ignore') as f:
    raw = f.read()
name_to_find = '$smartGroup'
try:
    root = ET.fromstring(raw)
    for g in root.iter('computer_group'):
        if (g.findtext('name') or '').strip() == name_to_find:
            print(g.findtext('id'))
            sys.exit(0)
except ET.ParseError:
    pass
m = re.search(r'<id>(\d+)</id>\s*<n>' + re.escape(name_to_find) + r'</n>', raw)
if not m:
    m = re.search(r'<n>' + re.escape(name_to_find) + r'</n>\s*<id>(\d+)</id>', raw)
if m:
    print(m.group(1))
")
    rm -f "$tmp_groups_xml"

    if [[ -z "$group_id" ]]; then
        echo "ERROR: Smart Group '$smartGroup' not found."; exit 1
    fi
    echo "Found Smart Group '$smartGroup' (ID: $group_id)"

    tmp_group_xml=$(mktemp)
    /usr/bin/curl "$URL/JSSResource/computergroups/id/$group_id" \
      --silent \
      --header "Authorization: Bearer $bearer_token" \
      --header "Accept: application/xml" \
      --output "$tmp_group_xml"

    /usr/bin/python3 -c "
import sys
import xml.etree.ElementTree as ET
with open('$tmp_group_xml', 'r', encoding='utf-8', errors='ignore') as f:
    raw = f.read()
try:
    root = ET.fromstring(raw)
    for c in root.iter('computer'):
        cid  = str(c.findtext('id') or '').strip()
        name = str(c.findtext('name') or 'Unknown').replace('\t',' ').replace(',',';')
        if cid:
            print(cid + '\t' + name + '\t')
except ET.ParseError as e:
    print(f'XML error: {e}', file=sys.stderr)
" >> "$tmp_computers"
    rm -f "$tmp_group_xml"

elif [[ -n "$department" ]]; then
    fetch_all_pages "$department"

else
    fetch_all_pages ""
fi

total_computers=$(wc -l < "$tmp_computers" | tr -d ' ')
echo "A total of $total_computers computers will be processed..."

if [[ "$total_computers" -eq 0 ]]; then
    echo "No computers found. Check your filter and try again."; exit 1
fi

tmp_computers_summary=$(mktemp)
> "$tmp_computers_summary"

################################################################################
# 6. CSV header
################################################################################
CSV_HEADER="Computer Name,Username,Date,Total Duration (Minutes),Total Duration (Formatted),Applications"
if [[ "$perComputer" == false ]]; then
    echo "$CSV_HEADER" > "$tmpOutput"
fi

################################################################################
# 7. Process each computer
################################################################################
current_computer=0
grand_total_minutes=0

while IFS=$'\t' read -r computerID computerName computerUser; do
    ((current_computer++))
    echo -ne "\rProcessing: $current_computer/$total_computers ($computerName)          "

    if [[ -z "$computerUser" ]]; then
        user_response=$(/usr/bin/curl \
          "$URL/api/v1/computers-inventory/$computerID?section=USER_AND_LOCATION" \
          --silent \
          --header "Authorization: Bearer $bearer_token" \
          --header "Accept: application/json")
        computerUser=$(echo "$user_response" | /usr/bin/python3 -c "
import sys, json
data = json.load(sys.stdin)
print(str((data.get('userAndLocation') or {}).get('username', '') or '').strip())
")
    fi

    printf '%s\t%s\t%s\n' "$computerID" "$computerName" "$computerUser" >> "$tmp_computers_summary"

    tmp_xml=$(mktemp)
    /usr/bin/curl \
      "$URL/JSSResource/computerapplicationusage/id/$computerID/${startDate}_${endDate}" \
      --silent \
      --header "Authorization: Bearer $bearer_token" \
      --header "Accept: text/xml" \
      --request GET \
      --output "$tmp_xml"

    xml_size=$(wc -c < "$tmp_xml" | tr -d ' ')
    if [[ "$xml_size" -lt 50 ]]; then rm -f "$tmp_xml"; continue; fi

    tmp_parsed=$(mktemp)
    /usr/bin/python3 "$tmp_parse_script" "$tmp_xml" > "$tmp_parsed"
    rm -f "$tmp_xml"

    if [[ ! -s "$tmp_parsed" ]]; then rm -f "$tmp_parsed"; continue; fi

    tmp_grouped=$(mktemp)
    /usr/bin/python3 "$tmp_agg_script" "$tmp_parsed" > "$tmp_grouped"
    rm -f "$tmp_parsed"

    if [[ "$perComputer" == true ]]; then
        file_label="${computerUser:-$computerName}"
        safe_name=$(echo "$file_label" | tr '/:*?"<>|\\' '_')
        compOutput="$outputDir/${safe_name}.csv"
        echo "$CSV_HEADER" > "$compOutput"
        comp_total_minutes=0
    fi

    while IFS=$'\x1f' read -r date appList totalMinutes; do
        [[ -z "$date" ]] && continue
        days_n=$(( totalMinutes / 1440 ))
        rem=$(( totalMinutes % 1440 ))
        hrs=$(( rem / 60 ))
        mins=$(( rem % 60 ))
        if (( days_n > 0 )); then
            fmt="${days_n} Days ${hrs} Hours ${mins} Minutes"
        elif (( hrs > 0 )); then
            fmt="${hrs} Hours ${mins} Minutes"
        else
            fmt="${mins} Minutes"
        fi
        local_row="${computerName},${computerUser},${date},${totalMinutes},${fmt},\"${appList}\""
        if [[ "$perComputer" == true ]]; then
            echo "$local_row" >> "$compOutput"
            comp_total_minutes=$(( comp_total_minutes + totalMinutes ))
        else
            echo "$local_row" >> "$tmpOutput"
        fi
        grand_total_minutes=$(( grand_total_minutes + totalMinutes ))
    done < "$tmp_grouped"
    rm -f "$tmp_grouped"

    if [[ "$perComputer" == true && "$addSum" == true ]]; then
        comp_hrs=$(( comp_total_minutes / 60 ))
        comp_mins=$(( comp_total_minutes % 60 ))
        echo "TOTAL,,,$comp_total_minutes,${comp_hrs} Hours ${comp_mins} Minutes," >> "$compOutput"
    fi

done < "$tmp_computers"

rm -f "$tmp_computers" "$tmp_parse_script" "$tmp_agg_script"
echo

################################################################################
# 8. Summary and finalise output
################################################################################
grand_hrs=$(( grand_total_minutes / 60 ))
grand_mins=$(( grand_total_minutes % 60 ))

if [[ "$addSum" == true ]]; then
    if [[ "$perComputer" == true ]]; then
        summaryFile="$outputDir/_Summary.csv"
        printf 'Report Date Range:,%s\n'                  "$startDate to $endDate"                  >  "$summaryFile"
        printf 'Total Computers Processed:,%s\n'          "$total_computers"                        >> "$summaryFile"
        printf 'Grand Total Duration (Minutes):,%s\n'     "$grand_total_minutes"                    >> "$summaryFile"
        printf 'Grand Total Duration:,%s\n'               "${grand_hrs} Hours ${grand_mins} Minutes" >> "$summaryFile"
        printf '\n'                                                                                  >> "$summaryFile"
        printf 'Username,Computer Name,Total Duration (Minutes),Total Duration (Formatted)\n'       >> "$summaryFile"

        while IFS=$'\t' read -r cID cName cUser; do
            [[ -z "$cID" ]] && continue
            file_label="${cUser:-$cName}"
            safe_name=$(echo "$file_label" | tr '/:*?"<>|\\' '_')
            compFile="$outputDir/${safe_name}.csv"
            if [[ -f "$compFile" ]]; then
                user_total=$(awk -F',' 'NR>1 && $1!="TOTAL" {sum += $4} END {print sum+0}' "$compFile")
                user_hrs=$(( user_total / 60 ))
                user_mins=$(( user_total % 60 ))
                printf '%s,%s,%s,%s\n' "$cUser" "$cName" "$user_total" "${user_hrs} Hours ${user_mins} Minutes" >> "$summaryFile"
            fi
        done < "$tmp_computers_summary"

        printf '\n'                                                                                  >> "$summaryFile"
        printf 'GRAND TOTAL,,%s,%s\n' "$grand_total_minutes" "${grand_hrs} Hours ${grand_mins} Minutes" >> "$summaryFile"
        echo "Summary file: $summaryFile"
    else
        printf 'TOTAL,,,%s,%s,\n' "$grand_total_minutes" "${grand_hrs} Hours ${grand_mins} Minutes" >> "$tmpOutput"
    fi
fi

rm -f "$tmp_computers_summary"

if [[ "$perComputer" == false ]]; then
    mv "$tmpOutput" "$outputFile"
    echo "Process completed! Results saved to: $outputFile"
else
    echo "Process completed! CSV files saved to: $outputDir"
fi

echo "Total computers processed: $total_computers"
printf 'Grand total usage: %s minutes (%s hours %s minutes)\n' "$grand_total_minutes" "$grand_hrs" "$grand_mins"

################################################################################
# 9. Invalidate token
################################################################################
/usr/bin/curl "$URL/api/v1/auth/invalidate-token" \
  --silent --request POST \
  --header "Authorization: Bearer $bearer_token" > /dev/null

exit 0
