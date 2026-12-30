package banking

//To fold all block comments:
//  Ctrl+K and Ctrl+/
//To unfold all block comments:
//  Ctrl+K and Ctrl+J

import (
  "context"
  "errors"
  "fmt"
  "strings"
  "unicode"
  "github.com/juan-carlos-trimino/go-logger"

  "github.com/jackc/pgx/v5/pgconn"
  "golang.org/x/text/runes"
  "golang.org/x/text/transform"
  "golang.org/x/text/unicode/norm"
)

/***
Notes:
In pgx, you can use named arguments for stored procedures by using the pgx.NamedArgs type, where parameter names are prefixed with
an @ symbol in the query string. The library will then automatically rewrite the query to use positional parameters ($1, $2, etc.)
before execution.
***/
const (
  minSlugLen = 3
  maxSlugLen = 63
  // SP_CUSTOMER_INFO = "CALL bs.sp_customer_info(@userName, @password, @customerType, @firstName, " +
  //  "@middleName, @lastName, @dateOfBirth, @taxIdentifier, @address1, @address2, @cityName, " +
  //  "@stateName, @countryName, @zipCode, @primaryEmail, @secondaryEmail, @primaryPhone, " +
  //  "@secondaryPhone)"

  // SP_CUSTOMER_INFO = "CALL bs.sp_customer_info(@userName, @password, @firstName, " +
  //  "@middleName, @lastName, @dateOfBirth, @taxIdentifier, @address1, @address2, @cityName, " +
  //  "@stateName, @countryName, @zipCode, @primaryEmail, @secondaryEmail, @primaryPhone, " +
  //  "@secondaryPhone)"
  // QR_GET_ALL_CUSTOMERS = "SELECT customer_id, customer_type, username, password_hash, " +
  //  "created_at, updated_at FROM bs.tbl_customer"
  QR_GET_ALL_CUSTOMERS_INFO = "SELECT customer_info_id, customer_id, first_name, COALESCE(middle_name, ''), " +
   "last_name, date_of_birth, tax_identifier, address_1, COALESCE(address_2, ''), city_name, state_name, " +
   "country_name, COALESCE(zip_code, ''), COALESCE(primary_email, ''), COALESCE(secondary_email, ''), primary_phone, COALESCE(secondary_phone, ''), " +
   "created_at, updated_at FROM bs.tbl_customer_info"
    // fmt.Printf("%s - %s - %s - %s - %s - %s -- %s -- %s - %s - %s - %s - %s - %s - %s - %s- %s - %s - %s\n",
    //  c.UserName, c.Password, c.CustomerType, c.FirstName, c.MiddleName, c.LastName, c.DateOfBirth,
    //  c.TaxIdentifier, c.Address1, c.Address2, c.CityName, c.StateName, c.CountryName, c.ZipCode, c.PrimaryEmail,
    //  c.SecondaryEmail, c.PrimaryPhone, c.SecondaryPhone)
)
var (
  ErrEmailTaken = errors.New("email is already registered")
  ErrUsernameTaken = errors.New("username is already taken")
  ErrSlugExhausted = errors.New("could not reserve a unique slug")
  blockedPrefixes = []string{"xn--", "staging-", "dev-", "test-", "prod-", "internal-"}
  blockedSuffixes = []string{"-admin", "-system"}
  /***
  Letters with strokes, slashes, or ligatures (ø, ł, đ, ß, æ, œ, þ) are standalone code points in Unicode with no canonical
  decomposition, so after NFD they remain non-ASCII bytes and fall into your else if b.Len() > 0 separator branch (turning søren
  into s-ren).
  ***/
  latinReplacer = strings.NewReplacer(
    "ß", "ss", "ẞ", "ss",
    "æ", "ae", "Æ", "ae",
    "œ", "oe", "Œ", "oe",
    "ø", "o", "Ø", "o",
    "ł", "l", "Ł", "l",
    "đ", "d", "Đ", "d",
    "ð", "d", "Ð", "d",
    "þ", "th", "Þ", "th")
)

type PendingTenant struct{
  Id int
  Slug string
  DbName string
  DbUser string
}

func isAllDigits(s string) bool {
  for idx := 0; idx < len(s) /* Reads the length from the string header */; idx++ {
    if s[idx] < '0' || s[idx] > '9' {
      return false
    }
  }
  return len(s) > 0  //If empty, returns false.
}

/***
Converts a raw username or organization name into a DNS-safe base slug that satisfies fin.tenants CHECK constraints (3..63 chars,
[a-z0-9-], non-numeric).
***/
func NormalizeSlug(raw string) string {
  raw = latinReplacer.Replace(raw)
  //Decompose accents (NFD) and drop combining marks, then lowercase.
  t := transform.Chain(norm.NFD, runes.Remove(runes.In(unicode.Mn)), norm.NFC)
  ascii, _, err := transform.String(t, raw)
  if err != nil {
    ascii = raw
  }
  ascii = strings.ToLower(ascii)
  //Keep only ASCII [a-z0-9]; collapse everything else into a single '-'.
  var b strings.Builder
  b.Grow(len(ascii))
  pendingHyphen := false
  for idx := 0; idx < len(ascii); idx++ {
    c := ascii[idx]
    isAlphaNum := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
    if isAlphaNum {
      if pendingHyphen && b.Len() > 0 {
        b.WriteByte('-')
      }
      b.WriteByte(c)
      pendingHyphen = false
    } else if b.Len() > 0 {
      pendingHyphen = true
    }
  }
  slug := b.String()
  //Guard blocked prefixes/suffixes and purely numeric or too-short values.
  for _, pf := range blockedPrefixes {
    if strings.HasPrefix(slug, pf) {
      slug = "s-" + slug
      break
    }
  }
  //
  if slug == "" || len(slug) < minSlugLen || isAllDigits(slug) {
    if slug == "" {
      slug = "slug"
    } else {
      slug = "s-" + slug
    }
    //len(slug) is already at least 3 whenever slug is non-empty; this branch is now purely a safety net. But if the minSlugLen
    //is raised later (say to 4 or 5), then the branch will sastify the minimum.
    if len(slug) < minSlugLen {
      slug += strings.Repeat("0", minSlugLen - len(slug))
    }
  }
  //Cap at 63 bytes without leaving a trailing hyphen.
  if len(slug) > maxSlugLen {
    slug = strings.TrimRight(slug[:maxSlugLen], "-")
  }
  //
  for _, sf := range blockedSuffixes {
    if strings.HasSuffix(slug, sf) {
      if len(slug) + 2 > maxSlugLen {
        slug = strings.TrimRight(slug[:maxSlugLen - 2], "-")
      }
      slug += "-s"
      break
    }
  }
  return slug
}

/***
Invokes fin.register_pending_tenant in a single round-trip and maps 23505 unique violations to typed sentinel errors.
***/
func DbRegisterPendingTenant(ctx context.Context, c *Customer) (*PendingTenant, error) {
  baseSlug := NormalizeSlug(c.User_name)
  dbPrefix := strings.ReplaceAll(baseSlug, "-", "_")
  var out PendingTenant
  db := GetBsInstance()
  err := db.bsPool.QueryRow(ctx, SP_REGISTER_PENDING_TENANT, c.User_name, c.Password, c.First_name, c.Middle_name, c.Last_name,
    c.Birth_date, c.Gender, c.Address1, c.Address2, c.City, c.County, c.State, c.Country, c.Zip_code, c.Email, c.Phone, baseSlug,
    dbPrefix, c.CorrelationId).Scan(&out.Id, &out.Slug, &out.DbName, &out.DbUser)
  if err != nil {
    logDbRegisterTenantError(c.User_name, err, c.CorrelationId)
    return nil, err
  }
  return &out, nil
}

func logDbRegisterTenantError(userName string, err error, correlationID string) {
  var pgErr *pgconn.PgError
  if errors.As(err, &pgErr) {
    if pgErr.Code == "23505" {
      switch pgErr.ConstraintName {
      case "uq_credentials_user_name",
           "uq_credentials_email",
           "idx_tenants_slug_covering":
        logger.LogError(fmt.Sprintf("[sqlstate=%s constraint=%s] %s", pgErr.Code, pgErr.ConstraintName, pgErr.Message), correlationID)
        return
      }
    }
    logger.LogError(fmt.Sprintf("[sqlstate=%s] register pending tenant failed for user_name=%s: %s", pgErr.Code, userName,
      pgErr.Message), correlationID)
    return
  }
  logger.LogError(fmt.Sprintf("Register pending tenant failed for user_name=%s: %s", userName, err.Error()), correlationID)
}
